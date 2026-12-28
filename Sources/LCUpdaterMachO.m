// LCAppUpdater — strict Mach-O dylib and code-signature validation.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterMachO.h"
#import <CommonCrypto/CommonDigest.h>
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <stdbool.h>
#import <stdlib.h>
#import <sys/stat.h>
#import <unistd.h>
#import <string.h>

static const uint32_t kMHMagic64 = 0xfeedfacf;
static const uint32_t kMHCigam64 = 0xcffaedfe;
static const uint32_t kFatMagic = 0xcafebabe;
static const uint32_t kFatCigam = 0xbebafeca;
static const uint32_t kFatMagic64 = 0xcafebabf;
static const uint32_t kFatCigam64 = 0xbfbafeca;
static const uint32_t kMHDylib = 6;
static const uint32_t kMHExecutable = 2;
static const uint32_t kCPUTypeARM64 = 0x0100000c;
static const uint32_t kLCCodeSignature = 0x1d;
static const uint32_t kMachHeader64Size = 32;
static const uint32_t kLinkeditDataCommandSize = 16;
static const uint32_t kMaxLoadCommandBytes = 16 * 1024 * 1024;
static const uint32_t kMaxLoadCommands = 65536;
enum { kMaxFatArchs = 64 };
/// Upper bound for a tweak dylib we will validate/replace.
/// Current LCAppUpdater.dylib is ~3.2 MB; 32 MB leaves 10x
/// headroom for plugin growth while still rejecting absurd
/// payloads (error pages, wrong assets) before parsing.
static const NSUInteger kMaxDylibBytes = 32 * 1024 * 1024;

static BOOL LCReadU32(const unsigned char *bytes, NSUInteger length, NSUInteger offset, BOOL swap, uint32_t *out) {
    if (!bytes || !out || offset > length || length - offset < 4) {
        return NO;
    }
    uint32_t value = 0;
    memcpy(&value, bytes + offset, sizeof(value));
    if (swap) {
        value = ((value & 0xff000000) >> 24) |
                ((value & 0x00ff0000) >> 8) |
                ((value & 0x0000ff00) << 8) |
                ((value & 0x000000ff) << 24);
    }
    *out = value;
    return YES;
}

static BOOL LCReadU64(const unsigned char *bytes, NSUInteger length, NSUInteger offset, BOOL swap, uint64_t *out) {
    // swap = big-endian storage (fat64 as written by lipo):
    // high word first. Little-endian storage (cigam64):
    // low word first. Treating both as high-first read a
    // LE fat64 slice offset/size byte-swapped by word.
    uint32_t first = 0;
    uint32_t second = 0;
    if (!LCReadU32(bytes, length, offset, swap, &first) ||
        !LCReadU32(bytes, length, offset + 4, swap, &second)) {
        return NO;
    }
    *out = swap ? (((uint64_t)first << 32) | second)
                : (((uint64_t)second << 32) | first);
    return YES;
}

static const uint32_t kLCSegment64 = 0x19;

// Load commands whose payload ranges are validated below.
// Values include LC_REQ_DYLD (0x80000000) where the format
// defines it that way.
static const uint32_t kLCUUID = 0x1b;
static const uint32_t kLCSegmentSplitInfo = 0x1e;
static const uint32_t kLCEncryptionInfo = 0x21;
static const uint32_t kLCDyldInfo = 0x22;
static const uint32_t kLCDyldInfoOnly = 0x80000022;
static const uint32_t kLCFunctionStarts = 0x26;
static const uint32_t kLCDataInCode = 0x29;
static const uint32_t kLCDylibCodeSignDRs = 0x2b;
static const uint32_t kLCEncryptionInfo64 = 0x2c;
static const uint32_t kLCLinkerOption = 0x2d;
static const uint32_t kLCLinkerOptimizationHint = 0x2e;
static const uint32_t kLCNote = 0x31;
static const uint32_t kLCBuildVersion = 0x32;
static const uint32_t kLCDyldExportsTrie = 0x80000033;
static const uint32_t kLCDyldChainedFixups = 0x80000034;
static const uint32_t kLCAtomInfo = 0x36;
static const uint32_t kLCFunctionVariants = 0x37;
static const uint32_t kLCFunctionVariantFixups = 0x38;
static const uint32_t kLCMain = 0x80000028;

/// linkedit_data_command family {cmd, cmdsize, dataoff,
/// datasize}: payload in __LINKEDIT past the commands.
/// LC_ATOM_INFO / LC_FUNCTION_VARIANTS(_FIXUPS) are the
/// same shape as the older members; leaving them out let
/// a crafted range past EOF pass the download gate and
/// let the rpath patcher overwrite their payload when it
/// sat in the header pad.
static BOOL LCIsLinkeditDataCommand(uint32_t cmd) {
    return cmd == kLCCodeSignature ||
        cmd == kLCSegmentSplitInfo ||
        cmd == kLCFunctionStarts ||
        cmd == kLCDataInCode ||
        cmd == kLCDylibCodeSignDRs ||
        cmd == kLCLinkerOptimizationHint ||
        cmd == kLCDyldExportsTrie ||
        cmd == kLCDyldChainedFixups ||
        cmd == kLCAtomInfo ||
        cmd == kLCFunctionVariants ||
        cmd == kLCFunctionVariantFixups;
}

/// Arm64 cpusubtypes dyld on current hardware can select:
/// CPU_SUBTYPE_ARM64_ALL (0), _V8 (1), ARM64E (2). The high
/// byte carries capability bits, not subtype identity.
static BOOL LCArm64SubtypeIsKnown(uint32_t cpusubtype) {
    uint32_t subtype = cpusubtype & 0x00ffffffu;
    return subtype == 0 || subtype == 1 || subtype == 2;
}

static BOOL LCReadU64LE(const unsigned char *bytes, NSUInteger length,
                        NSUInteger offset, uint64_t *out) {
    return LCReadU64(bytes, length, offset, NO, out);
}

/// A file range [offset, offset+size) inside the slice.
/// Empty ranges may point at the slice end; a nonempty
/// range must start at or after `minimumStart` (linkedit
/// data aliasing the header/load commands is not data
/// dyld can use, and letting it pass is how a crafted
/// dylib strands a rollback: the post-sign gate accepted
/// it, dyld rejected it at load).
static BOOL LCRangeIsInSlice(uint64_t offset, uint64_t size,
                             uint64_t sliceLength,
                             uint64_t minimumStart) {
    if (size == 0) {
        return offset <= sliceLength;
    }
    return offset >= minimumStart && offset <= sliceLength &&
        size <= sliceLength - offset;
}

/// An lc_str inside its own command: offset within the
/// command, nonempty, NUL-terminated before cmdsize ends.
/// The string bytes are never read past the command.
static BOOL LCCommandStringIsWellFormed(const unsigned char *bytes,
                                        NSUInteger length,
                                        uint32_t cmdOffset,
                                        uint32_t cmdsize,
                                        uint32_t stringFieldOffset,
                                        uint32_t minimumStringOffset) {
    uint32_t stringOffset = 0;
    if (cmdsize < stringFieldOffset + 4 ||
        !LCReadU32(bytes, length, cmdOffset + stringFieldOffset,
                   NO, &stringOffset) ||
        stringOffset < minimumStringOffset ||
        stringOffset >= cmdsize) {
        return NO;
    }
    const unsigned char *string =
        bytes + cmdOffset + stringOffset;
    NSUInteger available = cmdsize - stringOffset;
    return string[0] != '\0' &&
        memchr(string, '\0', available) != NULL;
}

/// Well-formed load-command chain with every payload range
/// the commands declare inside the slice: ncmds/sizeofcmds
/// in bounds, every cmdsize >= 8 and 4-aligned, the chain
/// ending exactly at header+sizeofcmds, segment and
/// section file ranges, linkedit-data / dyld-info /
/// encryption / note ranges, and command strings bounded
/// by their cmdsize. `length` is how many bytes of the
/// slice are readable at `bytes` (the whole slice, or just
/// the header+commands prefix when validating through a
/// descriptor); `sliceLength` is the slice's true size,
/// which payload ranges are judged against. A 32-byte
/// header alone (ncmds=0 or a chain running off the slice)
/// is not a dylib dyld could load, whatever its
/// magic/cpu/filetype say. 4-alignment (not 8) because
/// LiveContainer's LCPatchAddRPath writes LC_RPATH cmdsize
/// 44/28; dyld loads those, so rejecting them broke
/// self-update rpath-verify on device 2026-12-27.
static BOOL LCValidateLoadCommands(const unsigned char *bytes,
                                   NSUInteger length,
                                   uint64_t sliceLength,
                                   BOOL requireSegment) {
    uint32_t ncmds = 0;
    uint32_t sizeofcmds = 0;
    if (length < kMachHeader64Size ||
        sliceLength < kMachHeader64Size ||
        !LCReadU32(bytes, length, 16, NO, &ncmds) ||
        !LCReadU32(bytes, length, 20, NO, &sizeofcmds) ||
        ncmds == 0 || ncmds > kMaxLoadCommands ||
        sizeofcmds < 8 || sizeofcmds > kMaxLoadCommandBytes ||
        (uint64_t)sizeofcmds > sliceLength - kMachHeader64Size ||
        (uint64_t)sizeofcmds > (uint64_t)length - kMachHeader64Size) {
        return NO;
    }
    uint32_t cmdOffset = kMachHeader64Size;
    uint32_t commandsEnd = kMachHeader64Size + sizeofcmds;
    BOOL sawSegment = NO;
    NSUInteger uuidCount = 0;
    NSUInteger codeSignatureCount = 0;
    for (uint32_t i = 0; i < ncmds; i++) {
        if (cmdOffset > commandsEnd || commandsEnd - cmdOffset < 8) {
            return NO;
        }
        uint32_t cmd = 0;
        uint32_t cmdsize = 0;
        if (!LCReadU32(bytes, length, cmdOffset, NO, &cmd) ||
            !LCReadU32(bytes, length, cmdOffset + 4, NO, &cmdsize) ||
            cmdsize < 8 || (cmdsize & 3u) != 0 ||
            cmdsize > commandsEnd - cmdOffset) {
            return NO;
        }
        if (cmd == kLCSegment64) {
            // segment_command_64: cmd, cmdsize, segname[16],
            // vmaddr, vmsize, fileoff, filesize, maxprot,
            // initprot, nsects, flags; 80-byte sections
            // follow inside the command.
            uint64_t vmaddr = 0, vmsize = 0;
            uint64_t fileoff = 0, filesize = 0;
            uint32_t nsects = 0;
            if (cmdsize < 72 ||
                !LCReadU64LE(bytes, length, cmdOffset + 24, &vmaddr) ||
                !LCReadU64LE(bytes, length, cmdOffset + 32, &vmsize) ||
                !LCReadU64LE(bytes, length, cmdOffset + 40, &fileoff) ||
                !LCReadU64LE(bytes, length, cmdOffset + 48, &filesize) ||
                !LCReadU32(bytes, length, cmdOffset + 64, NO, &nsects) ||
                (uint64_t)cmdsize < 72 + (uint64_t)nsects * 80 ||
                filesize > vmsize ||
                !LCRangeIsInSlice(fileoff, filesize, sliceLength, 0)) {
                return NO;
            }
            for (uint32_t sec = 0; sec < nsects; sec++) {
                // section_64: sectname[16], segname[16],
                // addr, size, offset, align, reloff, nreloc,
                // flags, reserved1..3.
                NSUInteger secOff =
                    cmdOffset + 72 + (NSUInteger)sec * 80;
                uint64_t sectionAddr = 0, sectionSize = 0;
                uint32_t sectionOffset = 0, sectionFlags = 0;
                uint32_t reloff = 0, nreloc = 0;
                if (!LCReadU64LE(bytes, length, secOff + 32,
                                 &sectionAddr) ||
                    !LCReadU64LE(bytes, length, secOff + 40,
                                 &sectionSize) ||
                    !LCReadU32(bytes, length, secOff + 48, NO,
                               &sectionOffset) ||
                    !LCReadU32(bytes, length, secOff + 56, NO,
                               &reloff) ||
                    !LCReadU32(bytes, length, secOff + 60, NO,
                               &nreloc) ||
                    !LCReadU32(bytes, length, secOff + 64, NO,
                               &sectionFlags)) {
                    return NO;
                }
                // The section's virtual range must lie in
                // its segment's: dyld maps segments, so a
                // section addressed outside its segment is
                // not the image the section table claims
                // (zerofill included — __bss lives in the
                // segment's vmsize past its filesize).
                if (sectionSize > 0 &&
                    (sectionAddr < vmaddr ||
                     sectionAddr - vmaddr > vmsize ||
                     sectionSize >
                         vmsize - (sectionAddr - vmaddr))) {
                    return NO;
                }
                uint32_t sectionType = sectionFlags & 0xffu;
                // S_ZEROFILL / S_THREAD_LOCAL_ZEROFILL have
                // no file bytes; their offset is not a file
                // range. Every other section's bytes must
                // lie inside the slice: dyld maps the
                // segment, and a section running past EOF
                // faults or is rejected at load.
                if (sectionType != 0x1 && sectionType != 0x12 &&
                    !LCRangeIsInSlice(sectionOffset, sectionSize,
                                      sliceLength, 0)) {
                    return NO;
                }
                // Relocation entries (8 bytes each) likewise.
                if (nreloc > 0 &&
                    !LCRangeIsInSlice(reloff,
                                      (uint64_t)nreloc * 8,
                                      sliceLength, commandsEnd)) {
                    return NO;
                }
            }
            sawSegment = YES;
        } else if (LCIsLinkeditDataCommand(cmd)) {
            // linkedit_data_command {cmd, cmdsize, dataoff,
            // datasize}: the data lives past the load
            // commands (__LINKEDIT), never inside them.
            uint32_t dataoff = 0, datasize = 0;
            if (cmdsize < kLinkeditDataCommandSize ||
                !LCReadU32(bytes, length, cmdOffset + 8, NO, &dataoff) ||
                !LCReadU32(bytes, length, cmdOffset + 12, NO, &datasize) ||
                !LCRangeIsInSlice(dataoff, datasize, sliceLength,
                                  commandsEnd)) {
                return NO;
            }
            if (cmd == kLCCodeSignature) {
                codeSignatureCount++;
                if (datasize == 0) {
                    return NO;
                }
            }
        } else if (cmd == kLCDyldInfo || cmd == kLCDyldInfoOnly) {
            // dyld_info_command: five (off, size) pairs —
            // rebase, bind, weak bind, lazy bind, export.
            if (cmdsize < 48) {
                return NO;
            }
            for (uint32_t pair = 0; pair < 5; pair++) {
                uint32_t off = 0, size = 0;
                if (!LCReadU32(bytes, length,
                               cmdOffset + 8 + pair * 8, NO, &off) ||
                    !LCReadU32(bytes, length,
                               cmdOffset + 12 + pair * 8, NO, &size) ||
                    !LCRangeIsInSlice(off, size, sliceLength,
                                      commandsEnd)) {
                    return NO;
                }
            }
        } else if (cmd == kLCEncryptionInfo ||
                   cmd == kLCEncryptionInfo64) {
            uint32_t cryptoff = 0, cryptsize = 0;
            if (cmdsize < (cmd == kLCEncryptionInfo64 ? 24u : 20u) ||
                !LCReadU32(bytes, length, cmdOffset + 8, NO, &cryptoff) ||
                !LCReadU32(bytes, length, cmdOffset + 12, NO, &cryptsize) ||
                !LCRangeIsInSlice(cryptoff, cryptsize, sliceLength, 0)) {
                return NO;
            }
        } else if (cmd == kLCNote) {
            // note_command {cmd, cmdsize, data_owner[16],
            // offset u64, size u64}.
            uint64_t noteOffset = 0, noteSize = 0;
            if (cmdsize < 40 ||
                !LCReadU64LE(bytes, length, cmdOffset + 24, &noteOffset) ||
                !LCReadU64LE(bytes, length, cmdOffset + 32, &noteSize) ||
                !LCRangeIsInSlice(noteOffset, noteSize, sliceLength, 0)) {
                return NO;
            }
        } else if (cmd == kLCUUID) {
            if (cmdsize < 24) {
                return NO;
            }
            uuidCount++;
        } else if (cmd == 0xc || cmd == 0xd || // LC_LOAD_DYLIB / LC_ID_DYLIB
                   cmd == 0x80000018 ||        // LC_LOAD_WEAK_DYLIB
                   cmd == 0x8000001f ||        // LC_REEXPORT_DYLIB
                   cmd == 0x80000023 ||        // LC_LOAD_UPWARD_DYLIB
                   cmd == 0x20) {              // LC_LAZY_LOAD_DYLIB
            // dylib_command: name lc_str at +8, string at
            // or after the 24-byte fixed part.
            if (!LCCommandStringIsWellFormed(bytes, length, cmdOffset,
                                             cmdsize, 8, 24)) {
                return NO;
            }
        } else if (cmd == 0xe || cmd == 0xf || // LC_LOAD/ID_DYLINKER
                   cmd == 0x12 || cmd == 0x13 || // LC_SUB_FRAMEWORK/CLIENT
                   cmd == 0x14 || cmd == 0x15 || // LC_SUB_UMBRELLA/LIBRARY
                   cmd == 0x27 ||                // LC_DYLD_ENVIRONMENT
                   cmd == 0x8000001c) {          // LC_RPATH
            if (!LCCommandStringIsWellFormed(bytes, length, cmdOffset,
                                             cmdsize, 8, 12)) {
                return NO;
            }
        } else if (cmd == 0x10) { // LC_PREBOUND_DYLIB
            if (!LCCommandStringIsWellFormed(bytes, length, cmdOffset,
                                             cmdsize, 8, 20)) {
                return NO;
            }
        } else if (cmd == kLCLinkerOption) {
            // linker_option_command {cmd, cmdsize, count,
            // strings...}: count NUL-terminated strings
            // packed inside the command.
            uint32_t count = 0;
            if (cmdsize < 12 ||
                !LCReadU32(bytes, length, cmdOffset + 8, NO, &count) ||
                count > cmdsize) {
                return NO;
            }
            NSUInteger cursor = cmdOffset + 12;
            NSUInteger commandEnd = cmdOffset + cmdsize;
            for (uint32_t s = 0; s < count; s++) {
                if (cursor >= commandEnd ||
                    bytes[cursor] == '\0') {
                    return NO;
                }
                const unsigned char *nul = memchr(
                    bytes + cursor, '\0', commandEnd - cursor);
                if (!nul) {
                    return NO;
                }
                cursor = (NSUInteger)(nul - bytes) + 1;
            }
        } else if (cmd == kLCBuildVersion) {
            uint32_t ntools = 0;
            if (cmdsize < 24 ||
                !LCReadU32(bytes, length, cmdOffset + 20, NO, &ntools) ||
                (uint64_t)cmdsize < 24 + (uint64_t)ntools * 8) {
                return NO;
            }
        } else if (cmd == kLCMain) {
            uint64_t entryoff = 0;
            if (cmdsize < 24 ||
                !LCReadU64LE(bytes, length, cmdOffset + 8, &entryoff) ||
                entryoff >= sliceLength) {
                return NO;
            }
        }
        cmdOffset += cmdsize;
    }
    return cmdOffset == commandsEnd &&
        uuidCount <= 1 && codeSignatureCount <= 1 &&
        (!requireSegment || sawSegment);
}

typedef struct {
    uint32_t cputype;
    uint32_t cpusubtype;
    uint64_t offset;
    uint64_t size;
} LCFatArch;

/// Parse + validate a fat/fat64 arch table: count in
/// bounds, every slice in-bounds, clear of the header/
/// table, aligned as declared, fat64 reserved == 0, and
/// slices pairwise non-overlapping (a slice aliasing the
/// header or another slice is malformed, not a second
/// architecture). Returns arch count, 0 when malformed.
static uint32_t LCParseFatArchs(const unsigned char *bytes,
                                NSUInteger length,
                                uint32_t magic,
                                LCFatArch *outArchs) {
    BOOL swap = (magic == kFatCigam || magic == kFatCigam64);
    BOOL isFat64 = (magic == kFatMagic64 || magic == kFatCigam64);
    uint32_t count = 0;
    if (!LCReadU32(bytes, length, 4, swap, &count) ||
        count == 0 || count > kMaxFatArchs) {
        return 0;
    }
    NSUInteger archSize = isFat64 ? 32 : 20;
    uint64_t headerEnd = 8 + (uint64_t)count * archSize;
    if (headerEnd > length) {
        return 0;
    }
    for (uint32_t i = 0; i < count; i++) {
        NSUInteger offset = 8 + (NSUInteger)i * archSize;
        uint32_t cputype = 0;
        uint32_t cpusubtype = 0;
        uint32_t align = 0;
        uint64_t sliceOffset = 0;
        uint64_t sliceSize = 0;
        if (!LCReadU32(bytes, length, offset, swap, &cputype) ||
            !LCReadU32(bytes, length, offset + 4, swap,
                       &cpusubtype)) {
            return 0;
        }
        if (isFat64) {
            uint32_t reserved = 0;
            if (!LCReadU64(bytes, length, offset + 8, swap,
                           &sliceOffset) ||
                !LCReadU64(bytes, length, offset + 16, swap,
                           &sliceSize) ||
                !LCReadU32(bytes, length, offset + 24, swap,
                           &align) ||
                !LCReadU32(bytes, length, offset + 28, swap,
                           &reserved) ||
                reserved != 0) {
                return 0;
            }
        } else {
            uint32_t offset32 = 0;
            uint32_t size32 = 0;
            if (!LCReadU32(bytes, length, offset + 8, swap,
                           &offset32) ||
                !LCReadU32(bytes, length, offset + 12, swap,
                           &size32) ||
                !LCReadU32(bytes, length, offset + 16, swap,
                           &align)) {
                return 0;
            }
            sliceOffset = offset32;
            sliceSize = size32;
        }
        if (sliceSize < kMachHeader64Size ||
            sliceOffset < headerEnd ||
            sliceOffset > length ||
            sliceSize > (uint64_t)length - sliceOffset ||
            align > 31 ||
            (align > 0 &&
             (sliceOffset & ((1ULL << align) - 1)) != 0)) {
            return 0;
        }
        outArchs[i].cputype = cputype;
        outArchs[i].cpusubtype = cpusubtype;
        outArchs[i].offset = sliceOffset;
        outArchs[i].size = sliceSize;
    }
    for (uint32_t i = 0; i < count; i++) {
        for (uint32_t j = i + 1; j < count; j++) {
            uint64_t aEnd = outArchs[i].offset + outArchs[i].size;
            uint64_t bEnd = outArchs[j].offset + outArchs[j].size;
            if (outArchs[i].offset < bEnd &&
                outArchs[j].offset < aEnd) {
                return 0;
            }
        }
    }
    return count;
}

static BOOL LCDataLooksLikeArm64DylibSlice(const unsigned char *bytes, NSUInteger length) {
    if (!bytes || length < 32) {
        return NO;
    }
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    // Arm64 Mach-O is little-endian; a MH_CIGAM_64 header
    // is not an image dyld loads on arm64, however the
    // byte-swapped fields line up.
    if (magic != kMHMagic64) {
        return NO;
    }
    uint32_t cputype = 0;
    uint32_t cpusubtype = 0;
    uint32_t filetype = 0;
    if (!LCReadU32(bytes, length, 4, NO, &cputype) ||
        !LCReadU32(bytes, length, 8, NO, &cpusubtype) ||
        !LCReadU32(bytes, length, 12, NO, &filetype)) {
        return NO;
    }
    return cputype == kCPUTypeARM64 &&
        LCArm64SubtypeIsKnown(cpusubtype) &&
        filetype == kMHDylib &&
        LCValidateLoadCommands(bytes, length, length, YES);
}

static BOOL LCDataLooksLikeThinArm64Dylib(NSData *data) {
    return LCDataLooksLikeArm64DylibSlice((const unsigned char *)data.bytes, data.length);
}

static BOOL LCDataLooksLikeFatArm64Dylib(NSData *data, uint32_t magic) {
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    LCFatArch archs[kMaxFatArchs];
    uint32_t count = LCParseFatArchs(bytes, data.length, magic, archs);
    if (count == 0) {
        return NO;
    }
    // Every arm64 slice must be a valid dylib, not just
    // one: dyld selects by cpusubtype, so a valid arm64
    // slice must not vouch for a broken or MH_EXECUTE
    // arm64e slice beside it (the post-sign gate would
    // only reject it after the download was reported
    // installable). Duplicate arm64 subtypes make the
    // selection ambiguous. Non-arm64 slices are not
    // loaded here, but must at least be Mach-O slices.
    NSUInteger arm64Count = 0;
    for (uint32_t i = 0; i < count; i++) {
        const unsigned char *slice =
            bytes + (NSUInteger)archs[i].offset;
        if (archs[i].cputype != kCPUTypeARM64) {
            uint32_t sliceMagic = 0;
            memcpy(&sliceMagic, slice, sizeof(sliceMagic));
            if (sliceMagic != kMHMagic64 &&
                sliceMagic != kMHCigam64 &&
                sliceMagic != 0xfeedface &&
                sliceMagic != 0xcefaedfe) {
                return NO;
            }
            continue;
        }
        arm64Count++;
        if (!LCDataLooksLikeArm64DylibSlice(
                slice, (NSUInteger)archs[i].size)) {
            return NO;
        }
        // dyld selects on the fat table's subtype; the
        // slice header must agree with it.
        uint32_t sliceSubtype = 0;
        if (!LCReadU32(slice, (NSUInteger)archs[i].size, 8, NO,
                       &sliceSubtype) ||
            (sliceSubtype & 0x00ffffffu) !=
                (archs[i].cpusubtype & 0x00ffffffu)) {
            return NO;
        }
        for (uint32_t j = 0; j < i; j++) {
            if (archs[j].cputype == kCPUTypeARM64 &&
                (archs[j].cpusubtype & 0x00ffffffu) ==
                    (archs[i].cpusubtype & 0x00ffffffu)) {
                return NO;
            }
        }
    }
    return arm64Count > 0;
}

BOOL LCUpdaterDataIsMachODylib(NSData *data) {
    if (![data isKindOfClass:[NSData class]] || data.length < 32 || data.length > kMaxDylibBytes) {
        return NO;
    }
    const unsigned char *bytes = data.bytes;
    if (bytes[0] == '<' || bytes[0] == '{' || bytes[0] == '[') {
        return NO;
    }
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    if (magic == kFatMagic || magic == kFatCigam || magic == kFatMagic64 || magic == kFatCigam64) {
        return LCDataLooksLikeFatArm64Dylib(data, magic);
    }
    if (magic == kMHMagic64) {
        return LCDataLooksLikeThinArm64Dylib(data);
    }
    return NO;
}

static BOOL LCUpdaterSnapshotParsesArm64SliceSignature(const unsigned char *bytes,
                                                       NSUInteger available,
                                                       uint64_t sliceOffset,
                                                       uint64_t sliceSize,
                                                       LCUpdaterMachOCodeSignature *outSignature) {
    if (!bytes || !outSignature || available < kMachHeader64Size || sliceSize < kMachHeader64Size) {
        return NO;
    }
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    if (magic != kMHMagic64) {
        return NO; // arm64 Mach-O is little-endian
    }
    uint32_t cputype = 0;
    uint32_t ncmds = 0;
    uint32_t sizeofcmds = 0;
    if (!LCReadU32(bytes, available, 4, NO, &cputype) ||
        !LCReadU32(bytes, available, 16, NO, &ncmds) ||
        !LCReadU32(bytes, available, 20, NO, &sizeofcmds) ||
        cputype != kCPUTypeARM64) {
        return NO;
    }
    // Section/linkedit/string ranges must be in-bounds too,
    // not only the signature's: a slice dyld rejects at
    // load must not report a locatable signature.
    if (!LCValidateLoadCommands(bytes, available, sliceSize, NO)) {
        return NO;
    }
    if (ncmds == 0 || ncmds > kMaxLoadCommands ||
        sizeofcmds < 8 || sizeofcmds > kMaxLoadCommandBytes ||
        (uint64_t)sizeofcmds > sliceSize - kMachHeader64Size ||
        available - kMachHeader64Size < sizeofcmds) {
        return NO;
    }

    BOOL found = NO;
    uint32_t cmdOffset = kMachHeader64Size;
    uint32_t commandsEnd = kMachHeader64Size + sizeofcmds;
    for (uint32_t i = 0; i < ncmds; i++) {
        if (cmdOffset > commandsEnd || commandsEnd - cmdOffset < 8) {
            return NO;
        }
        uint32_t cmd = 0;
        uint32_t cmdsize = 0;
        if (!LCReadU32(bytes, available, cmdOffset, NO, &cmd) ||
            !LCReadU32(bytes, available, cmdOffset + 4, NO, &cmdsize)) {
            return NO;
        }
        if (cmdsize < 8 || (cmdsize & 3u) != 0 || cmdsize > commandsEnd - cmdOffset) {
            return NO;
        }
        if (cmd == kLCCodeSignature) {
            if (found || cmdsize < kLinkeditDataCommandSize) {
                return NO;
            }
            uint32_t dataOffset = 0;
            uint32_t dataSize = 0;
            if (!LCReadU32(bytes, available, cmdOffset + 8, NO, &dataOffset) ||
                !LCReadU32(bytes, available, cmdOffset + 12, NO, &dataSize) ||
                dataOffset < commandsEnd || dataSize == 0 ||
                (uint64_t)dataOffset + (uint64_t)dataSize > sliceSize) {
                return NO;
            }
            found = YES;
            outSignature->sliceOffset = sliceOffset;
            outSignature->signatureOffset = dataOffset;
            outSignature->signatureSize = dataSize;
        }
        cmdOffset += cmdsize;
    }
    return found && cmdOffset == commandsEnd;
}

NSUInteger LCUpdaterFindArm64CodeSignatures(NSData *data,
                                            LCUpdaterMachOCodeSignature *outSignatures,
                                            NSUInteger maxCount) {
    if (![data isKindOfClass:[NSData class]] || data.length < 8 ||
        !outSignatures || maxCount == 0) {
        return 0;
    }
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    NSUInteger length = data.length;
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));

    if (magic == kMHMagic64) {
        LCUpdaterMachOCodeSignature signature;
        memset(&signature, 0, sizeof(signature));
        if (!LCUpdaterSnapshotParsesArm64SliceSignature(bytes, length, 0, length, &signature)) {
            return 0;
        }
        outSignatures[0] = signature;
        return 1;
    }

    if (magic != kFatMagic && magic != kFatCigam &&
        magic != kFatMagic64 && magic != kFatCigam64) {
        return 0;
    }
    LCFatArch archs[kMaxFatArchs];
    uint32_t count = LCParseFatArchs(bytes, length, magic, archs);
    if (count == 0) {
        return 0;
    }
    NSUInteger foundCount = 0;
    for (uint32_t i = 0; i < count; i++) {
        if (archs[i].cputype != kCPUTypeARM64) {
            continue;
        }
        LCUpdaterMachOCodeSignature signature;
        memset(&signature, 0, sizeof(signature));
        if (!LCUpdaterSnapshotParsesArm64SliceSignature(
                bytes + (NSUInteger)archs[i].offset,
                (NSUInteger)archs[i].size,
                archs[i].offset,
                archs[i].size,
                &signature)) {
            return 0;
        }
        if (foundCount >= maxCount) {
            return 0;
        }
        outSignatures[foundCount++] = signature;
    }
    return foundCount;
}



// ---------------------------------------------------------------------------
// Per-slice provenance helpers (fat-aware UUID / rpath /
// codeLimit, and signed-vs-staged content binding). The
// post-sign gate used to parse the file head as a thin
// Mach-O, which rejects every fat dylib (the fat arch
// table is not a load-command chain) and binds content by
// LC_UUID alone (16 public bytes a swapped-in dylib can
// copy). These helpers give that gate the per-slice facts
// and the byte comparison signing actually preserves.
// ---------------------------------------------------------------------------

typedef struct {
    uint64_t offset;
    uint64_t size;
    uint32_t cputype;
    uint32_t cpusubtype;
} LCSliceRange;

static uint32_t LCBE32(const unsigned char *bytes, NSUInteger offset) {
    return ((uint32_t)bytes[offset] << 24) |
           ((uint32_t)bytes[offset + 1] << 16) |
           ((uint32_t)bytes[offset + 2] << 8) |
           (uint32_t)bytes[offset + 3];
}

/// Slice ranges of a thin or fat buffer. Structural
/// validation is the caller's job (LCUpdaterDataIsMachODylib
/// first); this only locates slices.
static BOOL LCParseSliceRanges(NSData *data, LCSliceRange *outRanges,
                               NSUInteger *outCount, BOOL *outIsFat) {
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    NSUInteger length = data.length;
    if (length < 8) {
        return NO;
    }
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    if (magic == kMHMagic64) {
        uint32_t cputype = 0, cpusubtype = 0;
        if (!LCReadU32(bytes, length, 4, NO, &cputype) ||
            !LCReadU32(bytes, length, 8, NO, &cpusubtype)) {
            return NO;
        }
        outRanges[0].offset = 0;
        outRanges[0].size = length;
        outRanges[0].cputype = cputype;
        outRanges[0].cpusubtype = cpusubtype;
        *outCount = 1;
        *outIsFat = NO;
        return YES;
    }
    if (magic != kFatMagic && magic != kFatCigam &&
        magic != kFatMagic64 && magic != kFatCigam64) {
        return NO;
    }
    LCFatArch archs[kMaxFatArchs];
    uint32_t count = LCParseFatArchs(bytes, length, magic, archs);
    if (count == 0) {
        return NO;
    }
    for (uint32_t i = 0; i < count; i++) {
        outRanges[i].offset = archs[i].offset;
        outRanges[i].size = archs[i].size;
        outRanges[i].cputype = archs[i].cputype;
        outRanges[i].cpusubtype = archs[i].cpusubtype;
    }
    *outCount = count;
    *outIsFat = YES;
    return YES;
}

/// CodeLimit declared by a signature SuperBlob in memory:
/// primary CodeDirectory required, every CodeDirectory
/// agreeing, entries after the index and non-overlapping
/// (same structural rules as the page-hash verifier, minus
/// the hashing). Returns 0 when malformed.
static uint64_t LCCodeLimitFromSignature(const unsigned char *slice,
                                         uint64_t sliceSize,
                                         uint32_t signatureOffset,
                                         uint32_t signatureSize) {
    if (signatureSize < 12 ||
        (uint64_t)signatureOffset + signatureSize > sliceSize) {
        return 0;
    }
    const unsigned char *blob = slice + signatureOffset;
    if (LCBE32(blob, 0) != 0xfade0cc0) { // CSMAGIC_SUPERBLOB
        return 0;
    }
    uint32_t superLength = LCBE32(blob, 4);
    uint32_t count = LCBE32(blob, 8);
    if (superLength < 12 || superLength > signatureSize ||
        count == 0 || count > 64 ||
        (uint64_t)12 + (uint64_t)count * 8 > superLength) {
        return 0;
    }
    uint32_t indexEnd = 12 + count * 8;
    uint32_t types[64];
    uint32_t offsets[64];
    uint32_t lengths[64];
    for (uint32_t i = 0; i < count; i++) {
        uint32_t type = LCBE32(blob, 12 + (NSUInteger)i * 8);
        uint32_t offset = LCBE32(blob, 16 + (NSUInteger)i * 8);
        if (offset < indexEnd || offset > superLength ||
            superLength - offset < 8) {
            return 0;
        }
        uint32_t blobLength = LCBE32(blob, offset + 4);
        if (blobLength < 8 || blobLength > superLength - offset) {
            return 0;
        }
        for (uint32_t j = 0; j < i; j++) {
            if (types[j] == type ||
                (offset < offsets[j] + lengths[j] &&
                 offsets[j] < offset + blobLength)) {
                return 0;
            }
        }
        types[i] = type;
        offsets[i] = offset;
        lengths[i] = blobLength;
    }
    uint64_t codeLimit = 0;
    BOOL foundPrimary = NO;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t type = types[i];
        BOOL isCodeDirectory = type == 0 ||
            (type >= 0x1000 && type < 0x10000);
        if (!isCodeDirectory) {
            continue;
        }
        const unsigned char *cd = blob + offsets[i];
        if (lengths[i] < 44 || LCBE32(cd, 0) != 0xfade0c02) {
            return 0;
        }
        uint32_t cdLength = LCBE32(cd, 4);
        uint32_t version = LCBE32(cd, 8);
        if (cdLength < 44 || cdLength > lengths[i]) {
            return 0;
        }
        uint64_t entryCodeLimit = LCBE32(cd, 32);
        if (version >= 0x20300) {
            if (cdLength < 64) {
                return 0;
            }
            uint64_t codeLimit64 =
                ((uint64_t)LCBE32(cd, 56) << 32) | LCBE32(cd, 60);
            if (codeLimit64 != 0) {
                entryCodeLimit = codeLimit64;
            }
        }
        if (entryCodeLimit == 0 ||
            entryCodeLimit < signatureOffset ||
            entryCodeLimit > sliceSize) {
            return 0;
        }
        if (type == 0) {
            foundPrimary = YES;
        }
        if (codeLimit == 0) {
            codeLimit = entryCodeLimit;
        } else if (entryCodeLimit != codeLimit) {
            return 0;
        }
    }
    return foundPrimary ? codeLimit : 0;
}

/// Fill one slice's info from its load commands. The slice
/// must already have passed LCDataLooksLikeArm64DylibSlice
/// (via LCUpdaterDataIsMachODylib on the whole buffer).
static BOOL LCFillSliceInfo(const unsigned char *bytes,
                            LCSliceRange range,
                            LCUpdaterMachOSliceInfo *info) {
    const unsigned char *slice = bytes + (NSUInteger)range.offset;
    NSUInteger sliceLength = (NSUInteger)range.size;
    memset(info, 0, sizeof(*info));
    info->sliceOffset = range.offset;
    info->sliceSize = range.size;
    info->cputype = range.cputype;
    uint32_t headerSubtype = 0;
    if (!LCReadU32(slice, sliceLength, 8, NO, &headerSubtype)) {
        return NO;
    }
    info->cpusubtype = headerSubtype;
    uint32_t ncmds = 0, sizeofcmds = 0;
    if (!LCReadU32(slice, sliceLength, 16, NO, &ncmds) ||
        !LCReadU32(slice, sliceLength, 20, NO, &sizeofcmds)) {
        return NO;
    }
    uint32_t cmdOffset = kMachHeader64Size;
    uint32_t commandsEnd = kMachHeader64Size + sizeofcmds;
    for (uint32_t i = 0; i < ncmds; i++) {
        uint32_t cmd = 0, cmdsize = 0;
        if (cmdOffset > commandsEnd ||
            commandsEnd - cmdOffset < 8 ||
            !LCReadU32(slice, sliceLength, cmdOffset, NO, &cmd) ||
            !LCReadU32(slice, sliceLength, cmdOffset + 4, NO,
                       &cmdsize) ||
            cmdsize < 8 || cmdsize > commandsEnd - cmdOffset) {
            return NO;
        }
        if (cmd == kLCUUID) {
            if (info->hasUUID || cmdsize < 24) {
                return NO;
            }
            memcpy(info->uuid, slice + cmdOffset + 8, 16);
            info->hasUUID = YES;
        } else if (cmd == kLCCodeSignature) {
            uint32_t dataoff = 0, datasize = 0;
            if (info->signatureSize != 0 || cmdsize < 16 ||
                !LCReadU32(slice, sliceLength, cmdOffset + 8, NO,
                           &dataoff) ||
                !LCReadU32(slice, sliceLength, cmdOffset + 12, NO,
                           &datasize)) {
                return NO;
            }
            info->signatureOffset = dataoff;
            info->signatureSize = datasize;
        }
        cmdOffset += cmdsize;
    }
    if (cmdOffset != commandsEnd) {
        return NO;
    }
    if (info->signatureSize != 0) {
        info->codeLimit = LCCodeLimitFromSignature(
            slice, range.size, info->signatureOffset,
            info->signatureSize);
        if (info->codeLimit == 0) {
            return NO;
        }
    }
    return YES;
}

NSUInteger LCUpdaterMachOArm64SliceInfos(
    NSData *data,
    LCUpdaterMachOSliceInfo *outInfos,
    NSUInteger maxCount) {
    if (!outInfos || maxCount == 0 ||
        !LCUpdaterDataIsMachODylib(data)) {
        return 0;
    }
    LCSliceRange ranges[kMaxFatArchs];
    NSUInteger rangeCount = 0;
    BOOL isFat = NO;
    if (!LCParseSliceRanges(data, ranges, &rangeCount, &isFat)) {
        return 0;
    }
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    NSUInteger found = 0;
    for (NSUInteger i = 0; i < rangeCount; i++) {
        if (ranges[i].cputype != kCPUTypeARM64) {
            continue;
        }
        if (found >= maxCount ||
            !LCFillSliceInfo(bytes, ranges[i], &outInfos[found])) {
            return 0;
        }
        found++;
    }
    return found;
}

NSArray<NSArray<NSString *> *> *LCUpdaterMachOArm64SliceRPaths(
    NSData *data) {
    if (!LCUpdaterDataIsMachODylib(data)) {
        return nil;
    }
    LCSliceRange ranges[kMaxFatArchs];
    NSUInteger rangeCount = 0;
    BOOL isFat = NO;
    if (!LCParseSliceRanges(data, ranges, &rangeCount, &isFat)) {
        return nil;
    }
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    NSMutableArray<NSArray<NSString *> *> *allRPaths =
        [NSMutableArray array];
    for (NSUInteger r = 0; r < rangeCount; r++) {
        if (ranges[r].cputype != kCPUTypeARM64) {
            continue;
        }
        const unsigned char *slice =
            bytes + (NSUInteger)ranges[r].offset;
        NSUInteger sliceLength = (NSUInteger)ranges[r].size;
        uint32_t ncmds = 0, sizeofcmds = 0;
        if (!LCReadU32(slice, sliceLength, 16, NO, &ncmds) ||
            !LCReadU32(slice, sliceLength, 20, NO, &sizeofcmds)) {
            return nil;
        }
        NSMutableArray<NSString *> *rpaths = [NSMutableArray array];
        uint32_t cmdOffset = kMachHeader64Size;
        uint32_t commandsEnd = kMachHeader64Size + sizeofcmds;
        for (uint32_t i = 0; i < ncmds; i++) {
            uint32_t cmd = 0, cmdsize = 0;
            if (cmdOffset > commandsEnd ||
                commandsEnd - cmdOffset < 8 ||
                !LCReadU32(slice, sliceLength, cmdOffset, NO, &cmd) ||
                !LCReadU32(slice, sliceLength, cmdOffset + 4, NO,
                           &cmdsize) ||
                cmdsize < 8 || cmdsize > commandsEnd - cmdOffset) {
                return nil;
            }
            if (cmd == 0x8000001c) { // LC_RPATH
                uint32_t stringOffset = 0;
                if (cmdsize < 12 ||
                    !LCReadU32(slice, sliceLength, cmdOffset + 8,
                               NO, &stringOffset) ||
                    stringOffset < 12 ||
                    stringOffset >= cmdsize) {
                    return nil;
                }
                // Bounded by the command: the string must
                // terminate inside cmdsize (the validator
                // already proved this; re-checking keeps
                // this reader safe on its own).
                const unsigned char *string =
                    slice + cmdOffset + stringOffset;
                NSUInteger available = cmdsize - stringOffset;
                const unsigned char *nul =
                    memchr(string, '\0', available);
                if (!nul || nul == string) {
                    return nil;
                }
                NSString *rpath = [[NSString alloc]
                    initWithBytes:string
                           length:(NSUInteger)(nul - string)
                         encoding:NSUTF8StringEncoding];
                if (!rpath) {
                    return nil;
                }
                [rpaths addObject:rpath];
            }
            cmdOffset += cmdsize;
        }
        if (cmdOffset != commandsEnd) {
            return nil;
        }
        [allRPaths addObject:[rpaths copy]];
    }
    return allRPaths.count ? [allRPaths copy] : nil;
}

static BOOL LCRangeIsZeroBytes(const unsigned char *bytes,
                               uint64_t start, uint64_t end) {
    for (uint64_t i = start; i < end; i++) {
        if (bytes[i] != 0) {
            return NO;
        }
    }
    return YES;
}

/// Does any data range the staged slice's load commands
/// reference overlap [rangeStart, rangeEnd) — the header
/// pad an added LC_CODE_SIGNATURE would occupy? Zero pad
/// alone is not proof: zero-filled referenced data (a
/// section starting exactly at commandsEnd) is data, not
/// pad, and signing overwriting it is a content change
/// the byte comparison cannot see. The header segment
/// (fileoff 0) is exempt as a range — it legitimately
/// contains the header and pad; its sections bound the
/// real data. Encryption ranges starting before the pad
/// likewise cover a whole segment and are bounded by
/// their sections; one starting inside/after the pad
/// counts. Malformed command fields return YES (fail
/// closed); the caller has normally validated the chain.
static BOOL LCStagedDataOverlapsRange(const unsigned char *slice,
                                      NSUInteger length,
                                      uint64_t rangeStart,
                                      uint64_t rangeEnd) {
    uint32_t ncmds = 0, sizeofcmds = 0;
    if (!LCReadU32(slice, length, 16, NO, &ncmds) ||
        !LCReadU32(slice, length, 20, NO, &sizeofcmds)) {
        return YES;
    }
    uint32_t commandsEnd = kMachHeader64Size + sizeofcmds;
    uint32_t cmdOffset = kMachHeader64Size;
    // A referenced range [start, start+size) overlapping
    // the pad, with start >= commandsEnd counting even
    // when it begins exactly at commandsEnd (firstData
    // equality: data at commandsEnd is not pad).
    #define LC_RANGE_OVERLAPS(start, size) \
        ((size) > 0 && (start) < rangeEnd && \
         rangeStart < (start) + (size))
    for (uint32_t i = 0; i < ncmds; i++) {
        uint32_t cmd = 0, cmdsize = 0;
        if (cmdOffset > commandsEnd ||
            commandsEnd - cmdOffset < 8 ||
            !LCReadU32(slice, length, cmdOffset, NO, &cmd) ||
            !LCReadU32(slice, length, cmdOffset + 4, NO,
                       &cmdsize) ||
            cmdsize < 8 || cmdsize > commandsEnd - cmdOffset) {
            return YES;
        }
        if (cmd == kLCSegment64) {
            uint64_t fileoff = 0, filesize = 0;
            uint32_t nsects = 0;
            if (cmdsize < 72 ||
                !LCReadU64LE(slice, length, cmdOffset + 40,
                             &fileoff) ||
                !LCReadU64LE(slice, length, cmdOffset + 48,
                             &filesize) ||
                !LCReadU32(slice, length, cmdOffset + 64, NO,
                           &nsects) ||
                (uint64_t)cmdsize < 72 + (uint64_t)nsects * 80) {
                return YES;
            }
            if (fileoff != 0 &&
                LC_RANGE_OVERLAPS(fileoff, filesize)) {
                return YES;
            }
            for (uint32_t sec = 0; sec < nsects; sec++) {
                NSUInteger secOff =
                    cmdOffset + 72 + (NSUInteger)sec * 80;
                uint64_t sectionSize = 0;
                uint32_t sectionOffset = 0, sectionFlags = 0;
                if (!LCReadU64LE(slice, length, secOff + 40,
                                 &sectionSize) ||
                    !LCReadU32(slice, length, secOff + 48, NO,
                               &sectionOffset) ||
                    !LCReadU32(slice, length, secOff + 64, NO,
                               &sectionFlags)) {
                    return YES;
                }
                uint32_t sectionType = sectionFlags & 0xffu;
                if (sectionType != 0x1 && sectionType != 0x12 &&
                    LC_RANGE_OVERLAPS(sectionOffset,
                                      sectionSize)) {
                    return YES;
                }
            }
        } else if (LCIsLinkeditDataCommand(cmd)) {
            uint32_t dataoff = 0, datasize = 0;
            if (cmdsize < kLinkeditDataCommandSize ||
                !LCReadU32(slice, length, cmdOffset + 8, NO,
                           &dataoff) ||
                !LCReadU32(slice, length, cmdOffset + 12, NO,
                           &datasize)) {
                return YES;
            }
            if (LC_RANGE_OVERLAPS(dataoff, datasize)) {
                return YES;
            }
        } else if (cmd == kLCDyldInfo ||
                   cmd == kLCDyldInfoOnly) {
            if (cmdsize < 48) {
                return YES;
            }
            for (uint32_t pair = 0; pair < 5; pair++) {
                uint32_t off = 0, size = 0;
                if (!LCReadU32(slice, length,
                               cmdOffset + 8 + pair * 8, NO,
                               &off) ||
                    !LCReadU32(slice, length,
                               cmdOffset + 12 + pair * 8, NO,
                               &size)) {
                    return YES;
                }
                if (LC_RANGE_OVERLAPS(off, size)) {
                    return YES;
                }
            }
        } else if (cmd == kLCEncryptionInfo ||
                   cmd == kLCEncryptionInfo64) {
            uint32_t cryptoff = 0, cryptsize = 0;
            if (cmdsize < (cmd == kLCEncryptionInfo64
                               ? 24u : 20u) ||
                !LCReadU32(slice, length, cmdOffset + 8, NO,
                           &cryptoff) ||
                !LCReadU32(slice, length, cmdOffset + 12, NO,
                           &cryptsize)) {
                return YES;
            }
            if (cryptoff >= commandsEnd &&
                LC_RANGE_OVERLAPS(cryptoff, cryptsize)) {
                return YES;
            }
        } else if (cmd == kLCNote) {
            uint64_t noteOffset = 0, noteSize = 0;
            if (cmdsize < 40 ||
                !LCReadU64LE(slice, length, cmdOffset + 24,
                             &noteOffset) ||
                !LCReadU64LE(slice, length, cmdOffset + 32,
                             &noteSize)) {
                return YES;
            }
            if (LC_RANGE_OVERLAPS(noteOffset, noteSize)) {
                return YES;
            }
        } else if (cmd == 0x2) { // LC_SYMTAB
            uint32_t symoff = 0, nsyms = 0;
            uint32_t stroff = 0, strsize = 0;
            if (cmdsize < 24 ||
                !LCReadU32(slice, length, cmdOffset + 8, NO,
                           &symoff) ||
                !LCReadU32(slice, length, cmdOffset + 12, NO,
                           &nsyms) ||
                !LCReadU32(slice, length, cmdOffset + 16, NO,
                           &stroff) ||
                !LCReadU32(slice, length, cmdOffset + 20, NO,
                           &strsize)) {
                return YES;
            }
            if (LC_RANGE_OVERLAPS(symoff,
                                  (uint64_t)nsyms * 16) ||
                LC_RANGE_OVERLAPS(stroff, strsize)) {
                return YES;
            }
        } else if (cmd == 0xb) { // LC_DYSYMTAB
            // Six (offset, count) tables after the index
            // fields: toc (8B), module table (56B in
            // 64-bit), extref (4B), indirect symbols
            // (4B), external relocations (8B), local
            // relocations (8B).
            static const uint32_t kTableFields[6] = {
                32, 40, 48, 56, 64, 72
            };
            static const uint32_t kEntrySizes[6] = {
                8, 56, 4, 4, 8, 8
            };
            if (cmdsize < 80) {
                return YES;
            }
            for (uint32_t t = 0; t < 6; t++) {
                uint32_t off = 0, count = 0;
                if (!LCReadU32(slice, length,
                               cmdOffset + kTableFields[t], NO,
                               &off) ||
                    !LCReadU32(slice, length,
                               cmdOffset + kTableFields[t] + 4,
                               NO, &count)) {
                    return YES;
                }
                if (LC_RANGE_OVERLAPS(
                        off,
                        (uint64_t)count * kEntrySizes[t])) {
                    return YES;
                }
            }
        }
        cmdOffset += cmdsize;
    }
    #undef LC_RANGE_OVERLAPS
    return cmdOffset != commandsEnd;
}

/// One 64-bit little-endian slice: signed == staged +
/// signing, byte for byte outside the places signing
/// legitimately writes (ncmds/sizeofcmds, an added/
/// rewritten LC_CODE_SIGNATURE command, __LINKEDIT
/// vmsize/filesize as long as the signed segment covers
/// the blob, the signature blob itself, and zero padding
/// around it). `requireUUID` is the arm64 rule (both
/// sides carry the same LC_UUID); a non-arm64 slice the
/// signer also signed is judged by the same rules except
/// a missing UUID does not reject — but a UUID present
/// on both sides must match, and one present on only
/// one side still fails the command-sequence comparison
/// below, since signing may add no command but the
/// signature.
static BOOL LCSignedSliceMatchesStaged(const unsigned char *staged,
                                       LCSliceRange stagedRange,
                                       const unsigned char *signedBytes,
                                       LCSliceRange signedRange,
                                       BOOL requireUUID) {
    const unsigned char *a = staged + (NSUInteger)stagedRange.offset;
    const unsigned char *b = signedBytes + (NSUInteger)signedRange.offset;
    NSUInteger aLength = (NSUInteger)stagedRange.size;
    NSUInteger bLength = (NSUInteger)signedRange.size;
    uint32_t aMagic = 0, bMagic = 0;
    uint32_t aCPUType = 0, bCPUType = 0;
    if (aLength < kMachHeader64Size ||
        bLength < kMachHeader64Size) {
        return NO;
    }
    memcpy(&aMagic, a, sizeof(aMagic));
    memcpy(&bMagic, b, sizeof(bMagic));
    if (aMagic != kMHMagic64 || bMagic != kMHMagic64 ||
        !LCReadU32(a, aLength, 4, NO, &aCPUType) ||
        !LCReadU32(b, bLength, 4, NO, &bCPUType) ||
        aCPUType != stagedRange.cputype ||
        bCPUType != signedRange.cputype ||
        !LCValidateLoadCommands(a, aLength, aLength, YES) ||
        !LCValidateLoadCommands(b, bLength, bLength, YES)) {
        return NO;
    }
    LCUpdaterMachOSliceInfo aInfo, bInfo;
    if (!LCFillSliceInfo(staged, stagedRange, &aInfo) ||
        !LCFillSliceInfo(signedBytes, signedRange, &bInfo) ||
        bInfo.signatureSize == 0 || bInfo.codeLimit == 0) {
        return NO;
    }
    if (requireUUID) {
        if (!aInfo.hasUUID || !bInfo.hasUUID ||
            memcmp(aInfo.uuid, bInfo.uuid, 16) != 0) {
            return NO;
        }
    } else if (aInfo.hasUUID && bInfo.hasUUID &&
               memcmp(aInfo.uuid, bInfo.uuid, 16) != 0) {
        return NO;
    }
    // Header identity outside ncmds/sizeofcmds (+16..+24).
    if (memcmp(a, b, 16) != 0 || memcmp(a + 24, b + 24, 8) != 0) {
        return NO;
    }
    uint32_t aNcmds = 0, aSizeofcmds = 0;
    uint32_t bNcmds = 0, bSizeofcmds = 0;
    if (!LCReadU32(a, aLength, 16, NO, &aNcmds) ||
        !LCReadU32(a, aLength, 20, NO, &aSizeofcmds) ||
        !LCReadU32(b, bLength, 16, NO, &bNcmds) ||
        !LCReadU32(b, bLength, 20, NO, &bSizeofcmds)) {
        return NO;
    }
    uint32_t aEnd = kMachHeader64Size + aSizeofcmds;
    uint32_t bEnd = kMachHeader64Size + bSizeofcmds;
    uint32_t aOff = kMachHeader64Size, bOff = kMachHeader64Size;
    uint32_t ai = 0, bi = 0;
    BOOL skippedAddedSignature = NO;
    NSUInteger signedLinkeditCount = 0;
    BOOL signedLinkeditCoversBlob = NO;
    while (ai < aNcmds || bi < bNcmds) {
        uint32_t aCmd = 0, aCmdsize = 0, bCmd = 0, bCmdsize = 0;
        if (ai < aNcmds &&
            (!LCReadU32(a, aLength, aOff, NO, &aCmd) ||
             !LCReadU32(a, aLength, aOff + 4, NO, &aCmdsize))) {
            return NO;
        }
        if (bi < bNcmds &&
            (!LCReadU32(b, bLength, bOff, NO, &bCmd) ||
             !LCReadU32(b, bLength, bOff + 4, NO, &bCmdsize))) {
            return NO;
        }
        // Signing may insert the one LC_CODE_SIGNATURE the
        // staged slice lacked (into header pad).
        if (bi < bNcmds && bCmd == kLCCodeSignature &&
            (ai >= aNcmds || aCmd != kLCCodeSignature)) {
            if (skippedAddedSignature) {
                return NO;
            }
            skippedAddedSignature = YES;
            bOff += bCmdsize;
            bi++;
            continue;
        }
        if (ai >= aNcmds || bi >= bNcmds ||
            aCmd != bCmd || aCmdsize != bCmdsize ||
            aCmdsize < 8 || aOff + aCmdsize > aEnd ||
            bOff + bCmdsize > bEnd) {
            return NO;
        }
        if (aCmd == kLCCodeSignature) {
            // dataoff/datasize are the signer's to rewrite.
        } else if (aCmd == kLCSegment64 && aCmdsize >= 72 &&
                   memcmp(a + aOff + 8, "__LINKEDIT", 10) == 0 &&
                   a[aOff + 18] == '\0' &&
                   memcmp(a + aOff + 8, b + bOff + 8, 16) == 0) {
            // __LINKEDIT sizes are the signer's to adjust
            // in either direction — growing to cover an
            // appended blob, or shrinking when a re-sign
            // writes a smaller blob than the staged one —
            // but the signed segment must actually cover
            // the blob it claims to describe, and every
            // other byte (vmaddr, fileoff, protections,
            // sections) must be identical.
            uint64_t bFileoff = 0, bFilesize = 0;
            if (memcmp(a + aOff, b + bOff, 32) != 0 ||
                memcmp(a + aOff + 40, b + bOff + 40, 8) != 0 ||
                memcmp(a + aOff + 56, b + bOff + 56,
                       aCmdsize - 56) != 0 ||
                !LCReadU64LE(b, bLength, bOff + 40,
                             &bFileoff) ||
                !LCReadU64LE(b, bLength, bOff + 48,
                             &bFilesize)) {
                return NO;
            }
            signedLinkeditCount++;
            uint64_t blobEnd = (uint64_t)bInfo.signatureOffset +
                bInfo.signatureSize;
            signedLinkeditCoversBlob =
                bFileoff <= bInfo.signatureOffset &&
                bFilesize >= blobEnd - bFileoff;
        } else if (memcmp(a + aOff, b + bOff, aCmdsize) != 0) {
            return NO;
        }
        aOff += aCmdsize;
        bOff += bCmdsize;
        ai++;
        bi++;
    }
    if (aOff != aEnd || bOff != bEnd ||
        signedLinkeditCount != 1 ||
        !signedLinkeditCoversBlob) {
        return NO;
    }
    // An added signature command must land in staged
    // header pad, never over referenced data — including
    // zero-filled data starting exactly at commandsEnd.
    if (bEnd > aEnd &&
        LCStagedDataOverlapsRange(a, aLength, aEnd, bEnd)) {
        return NO;
    }
    // Content up to the signature blob on each side
    // (codeLimit >= signatureOffset is enforced when the
    // CodeDirectory is parsed, so the blob itself is
    // never part of the binding).
    uint64_t stagedEnd = aInfo.signatureSize != 0
        ? aInfo.signatureOffset : aLength;
    uint64_t signedEnd = bInfo.signatureOffset;
    uint64_t bodyStart = aEnd > bEnd ? aEnd : bEnd;
    if (bodyStart > stagedEnd || bodyStart > signedEnd) {
        return NO;
    }
    // Pad the other side's commands grew into must have
    // been zero: signing overwriting staged data, or a
    // command vanishing into nonzero signed bytes, is a
    // content change.
    if (bodyStart > aEnd &&
        (bodyStart > aLength ||
         !LCRangeIsZeroBytes(a, aEnd, bodyStart))) {
        return NO;
    }
    if (bodyStart > bEnd &&
        !LCRangeIsZeroBytes(b, bEnd, bodyStart)) {
        return NO;
    }
    uint64_t commonEnd = stagedEnd < signedEnd
        ? stagedEnd : signedEnd;
    if (commonEnd > bodyStart &&
        memcmp(a + bodyStart, b + bodyStart,
               (NSUInteger)(commonEnd - bodyStart)) != 0) {
        return NO;
    }
    // Alignment padding between code end and blob on the
    // longer side must be zero, not smuggled content —
    // and a staged nonzero tail past the signed blob
    // offset must not be silently truncated away.
    if (stagedEnd > commonEnd &&
        !LCRangeIsZeroBytes(a, commonEnd, stagedEnd)) {
        return NO;
    }
    if (signedEnd > commonEnd) {
        // An appended signature sits past the staged end
        // behind bounded zero alignment padding (a page).
        if (signedEnd > aLength &&
            signedEnd - aLength > 16384) {
            return NO;
        }
        if (!LCRangeIsZeroBytes(b, commonEnd, signedEnd)) {
            return NO;
        }
    }
    // Nothing but zero padding may follow either blob.
    if (aInfo.signatureSize != 0 &&
        !LCRangeIsZeroBytes(
            a,
            (uint64_t)aInfo.signatureOffset +
                aInfo.signatureSize,
            aLength)) {
        return NO;
    }
    if (!LCRangeIsZeroBytes(
            b,
            (uint64_t)bInfo.signatureOffset +
                bInfo.signatureSize,
            bLength)) {
        return NO;
    }
    return YES;
}

/// Fat container bytes outside the slices — the gap
/// between the arch table and the first slice, between
/// slices, and after the last slice — must be zero in
/// both buffers. Slice offsets/sizes legitimately move
/// when signing grows a slice, so the header cannot be
/// byte-compared; but nonzero gap bytes are content
/// neither slice comparison binds, and a payload parked
/// there would ride through the post-sign gate unseen.
static BOOL LCFatGapsAreZero(NSData *data,
                             LCSliceRange *ranges,
                             NSUInteger count) {
    const unsigned char *bytes =
        (const unsigned char *)data.bytes;
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    BOOL isFat64 = magic == kFatMagic64 ||
        magic == kFatCigam64;
    uint64_t headerEnd = 8 + (uint64_t)count *
        (isFat64 ? 32 : 20);
    // Sort a copy of the ranges by offset (count <= 64).
    LCSliceRange sorted[kMaxFatArchs];
    memcpy(sorted, ranges, count * sizeof(LCSliceRange));
    for (NSUInteger i = 1; i < count; i++) {
        LCSliceRange key = sorted[i];
        NSUInteger j = i;
        while (j > 0 && sorted[j - 1].offset > key.offset) {
            sorted[j] = sorted[j - 1];
            j--;
        }
        sorted[j] = key;
    }
    uint64_t cursor = headerEnd;
    for (NSUInteger i = 0; i < count; i++) {
        if (sorted[i].offset < cursor ||
            !LCRangeIsZeroBytes(bytes, cursor,
                                sorted[i].offset)) {
            return NO;
        }
        cursor = sorted[i].offset + sorted[i].size;
    }
    return LCRangeIsZeroBytes(bytes, cursor, data.length);
}

BOOL LCUpdaterMachOSignedContentMatchesStaged(NSData *stagedData,
                                              NSData *signedData) {
    if (!LCUpdaterDataIsMachODylib(stagedData) ||
        !LCUpdaterDataIsMachODylib(signedData)) {
        return NO;
    }
    LCSliceRange stagedRanges[kMaxFatArchs];
    LCSliceRange signedRanges[kMaxFatArchs];
    NSUInteger stagedCount = 0, signedCount = 0;
    BOOL stagedFat = NO, signedFat = NO;
    if (!LCParseSliceRanges(stagedData, stagedRanges,
                            &stagedCount, &stagedFat) ||
        !LCParseSliceRanges(signedData, signedRanges,
                            &signedCount, &signedFat) ||
        stagedFat != signedFat || stagedCount != signedCount) {
        return NO;
    }
    if (stagedFat &&
        (!LCFatGapsAreZero(stagedData, stagedRanges,
                           stagedCount) ||
         !LCFatGapsAreZero(signedData, signedRanges,
                           signedCount))) {
        return NO;
    }
    const unsigned char *staged =
        (const unsigned char *)stagedData.bytes;
    const unsigned char *signedBytes =
        (const unsigned char *)signedData.bytes;
    BOOL sawArm64 = NO;
    for (NSUInteger i = 0; i < stagedCount; i++) {
        if (stagedRanges[i].cputype != signedRanges[i].cputype ||
            (stagedRanges[i].cpusubtype & 0x00ffffffu) !=
                (signedRanges[i].cpusubtype & 0x00ffffffu)) {
            return NO;
        }
        if (stagedRanges[i].cputype != kCPUTypeARM64) {
            // A non-arm64 slice the signer left alone is
            // byte-identical; one it also signed (some
            // signers sign every slice of a fat file) is
            // judged by the arm64 rules when it is a
            // 64-bit little-endian slice. A 32-bit or
            // big-endian slice (armv7 and friends) has no
            // such comparison here and must be untouched
            // — a fat file whose armv7 slice was signed
            // is refused, fail-closed.
            BOOL identical =
                stagedRanges[i].size == signedRanges[i].size &&
                memcmp(staged +
                           (NSUInteger)stagedRanges[i].offset,
                       signedBytes +
                           (NSUInteger)signedRanges[i].offset,
                       (NSUInteger)stagedRanges[i].size) == 0;
            if (identical) {
                continue;
            }
            if (!LCSignedSliceMatchesStaged(
                    staged, stagedRanges[i],
                    signedBytes, signedRanges[i], NO)) {
                return NO;
            }
            continue;
        }
        sawArm64 = YES;
        if (!LCSignedSliceMatchesStaged(staged, stagedRanges[i],
                                        signedBytes,
                                        signedRanges[i], YES)) {
            return NO;
        }
    }
    return sawArm64;
}


static const uint32_t kLCRPath = 0x8000001c; // LC_REQ_DYLD | LC_RPATH

/// Fold one declared data range into the header-pad
/// calculation: data starting at or after commandsEnd
/// bounds the pad (starting exactly AT commandsEnd is
/// data, not pad — the old `> commandsEnd` test let a
/// compact layout's zero-filled first bytes be overwritten
/// by the new command); data overlapping the commands
/// from before commandsEnd is malformed for patching
/// unless it is the header segment itself (fileoff 0,
/// whose real contents the section ranges bound).
/// Returns NO when the range forbids patching.
static BOOL LCNoteDataRange(uint64_t start, uint64_t size,
                            uint32_t commandsEnd,
                            BOOL isHeaderSegment,
                            uint64_t *minDataOffset) {
    if (size == 0) {
        return YES;
    }
    if (start >= commandsEnd) {
        if (start < *minDataOffset) {
            *minDataOffset = start;
        }
        return YES;
    }
    if (isHeaderSegment) {
        return YES;
    }
    // Starts inside/before the commands: either way the
    // pad calculation cannot trust this layout.
    (void)start;
    (void)size;
    return NO;
}

/// Insert one 8-aligned LC_RPATH into a thin slice in
/// `bytes` (mutable, slice at `sliceOffset`, `sliceLength`
/// bytes) unless already present. Returns 1 patched,
/// 0 already present, -1 cannot patch (no zero header pad
/// / malformed chain). LiveContainer's LCPatchAddRPath
/// writes cmdsize 44/28 (12 + rnd32(len+1,8)); ours is
/// 48/32 so the chain stays 8-aligned, and existing
/// rpaths are not duplicated on every update.
static int LCInsertRPath(unsigned char *bytes, NSUInteger sliceOffset,
                         NSUInteger sliceLength, const char *rpath) {
    unsigned char *slice = bytes + sliceOffset;
    uint32_t magic = 0;
    memcpy(&magic, slice, 4);
    if (magic != kMHMagic64 || sliceLength < kMachHeader64Size) {
        return -1;
    }
    uint32_t ncmds = 0, sizeofcmds = 0;
    memcpy(&ncmds, slice + 16, 4);
    memcpy(&sizeofcmds, slice + 20, 4);
    if (ncmds == 0 || ncmds > kMaxLoadCommands ||
        sizeofcmds < 8 || sizeofcmds > kMaxLoadCommandBytes ||
        (uint64_t)sizeofcmds > (uint64_t)sliceLength - kMachHeader64Size) {
        return -1;
    }
    uint32_t commandsEnd = kMachHeader64Size + sizeofcmds;
    uint32_t cmdOffset = kMachHeader64Size;
    // First real data byte at or after the commands: zero
    // pad alone is not proof (zero-filled section data can
    // sit right behind the commands; review B3 2026-12-27).
    uint64_t minDataOffset = sliceLength;
    for (uint32_t i = 0; i < ncmds; i++) {
        if (cmdOffset > commandsEnd || commandsEnd - cmdOffset < 8) {
            return -1;
        }
        uint32_t cmd = 0, cmdsize = 0;
        memcpy(&cmd, slice + cmdOffset, 4);
        memcpy(&cmdsize, slice + cmdOffset + 4, 4);
        if (cmdsize < 8 || (cmdsize & 3u) != 0 ||
            cmdsize > commandsEnd - cmdOffset) {
            return -1;
        }
        if (cmd == kLCRPath && cmdsize >= 12) {
            uint32_t pathOffset = 0;
            memcpy(&pathOffset, slice + cmdOffset + 8, 4);
            if (pathOffset >= 12 && pathOffset < cmdsize) {
                const char *existing = (const char *)slice + cmdOffset + pathOffset;
                NSUInteger maxLen = cmdsize - pathOffset;
                if (strnlen(existing, maxLen) == strlen(rpath) &&
                    strncmp(existing, rpath, maxLen) == 0) {
                    return 0;
                }
            }
        }
        if (cmd == kLCSegment64) {
            if (cmdsize < 72) {
                return -1;
            }
            uint64_t fileoff = 0, filesize = 0;
            uint32_t nsects = 0;
            memcpy(&fileoff, slice + cmdOffset + 40, 8);
            memcpy(&filesize, slice + cmdOffset + 48, 8);
            memcpy(&nsects, slice + cmdOffset + 64, 4);
            if ((uint64_t)cmdsize < 72 + (uint64_t)nsects * 80 ||
                !LCNoteDataRange(fileoff, filesize, commandsEnd,
                                 fileoff == 0, &minDataOffset)) {
                return -1;
            }
            for (uint32_t sec = 0; sec < nsects; sec++) {
                uint64_t secOff = cmdOffset + 72 + (uint64_t)sec * 80;
                uint32_t offset = 0, flags = 0;
                uint64_t size = 0;
                memcpy(&size, slice + secOff + 40, 8);
                memcpy(&offset, slice + secOff + 48, 4);
                memcpy(&flags, slice + secOff + 64, 4);
                uint32_t sectionType = flags & 0xffu;
                if (sectionType == 0x1 || sectionType == 0x12) {
                    continue; // zerofill: no file bytes
                }
                if (!LCNoteDataRange(offset, size, commandsEnd,
                                     NO, &minDataOffset)) {
                    return -1;
                }
            }
        } else if (LCIsLinkeditDataCommand(cmd)) {
            // linkedit_data_command; every such command
            // counts, including the ones a segment table
            // might not cover (split info, optimization
            // hint, chained fixups were missing before).
            if (cmdsize < 16) {
                return -1;
            }
            uint32_t dataoff = 0, datasize = 0;
            memcpy(&dataoff, slice + cmdOffset + 8, 4);
            memcpy(&datasize, slice + cmdOffset + 12, 4);
            if (!LCNoteDataRange(dataoff, datasize, commandsEnd,
                                 NO, &minDataOffset)) {
                return -1;
            }
        } else if (cmd == kLCDyldInfo || cmd == kLCDyldInfoOnly) {
            if (cmdsize < 48) {
                return -1;
            }
            for (uint32_t pair = 0; pair < 5; pair++) {
                uint32_t off = 0, size = 0;
                memcpy(&off, slice + cmdOffset + 8 + pair * 8, 4);
                memcpy(&size, slice + cmdOffset + 12 + pair * 8, 4);
                if (!LCNoteDataRange(off, size, commandsEnd,
                                     NO, &minDataOffset)) {
                    return -1;
                }
            }
        } else if (cmd == kLCEncryptionInfo ||
                   cmd == kLCEncryptionInfo64) {
            if (cmdsize < (cmd == kLCEncryptionInfo64 ? 24u : 20u)) {
                return -1;
            }
            uint32_t cryptoff = 0, cryptsize = 0;
            memcpy(&cryptoff, slice + cmdOffset + 8, 4);
            memcpy(&cryptsize, slice + cmdOffset + 12, 4);
            // The encrypted range normally covers a whole
            // segment starting before the commands end
            // (often at 0): only its start bounds the pad
            // when it starts at/after commandsEnd.
            if (cryptsize > 0 && cryptoff >= commandsEnd &&
                cryptoff < minDataOffset) {
                minDataOffset = cryptoff;
            }
        } else if (cmd == kLCNote) {
            if (cmdsize < 40) {
                return -1;
            }
            uint64_t noteOffset = 0, noteSize = 0;
            memcpy(&noteOffset, slice + cmdOffset + 24, 8);
            memcpy(&noteSize, slice + cmdOffset + 32, 8);
            if (!LCNoteDataRange(noteOffset, noteSize, commandsEnd,
                                 NO, &minDataOffset)) {
                return -1;
            }
        }
        cmdOffset += cmdsize;
    }
    if (cmdOffset != commandsEnd) {
        return -1;
    }
    uint32_t cmdsize = (uint32_t)((12 + strlen(rpath) + 1 + 7) & ~7u);
    if ((uint64_t)commandsEnd + cmdsize > sliceLength ||
        (uint64_t)commandsEnd + cmdsize > minDataOffset) {
        return -1;
    }
    // Header pad must be zero; nonzero bytes are section
    // data the new command would overwrite.
    for (uint32_t i = 0; i < cmdsize; i++) {
        if (slice[commandsEnd + i] != 0) {
            return -1;
        }
    }
    unsigned char *command = slice + commandsEnd;
    uint32_t pathOffset = 12;
    memcpy(command, &kLCRPath, 4);
    memcpy(command + 4, &cmdsize, 4);
    memcpy(command + 8, &pathOffset, 4);
    memcpy(command + 12, rpath, strlen(rpath) + 1);
    ncmds += 1;
    sizeofcmds += cmdsize;
    memcpy(slice + 16, &ncmds, 4);
    memcpy(slice + 20, &sizeofcmds, 4);
    return 1;
}

static BOOL LCWriteAllAt(int fd, const unsigned char *bytes,
                         NSUInteger length, uint64_t offset) {
    NSUInteger written = 0;
    while (written < length) {
        ssize_t count = pwrite(fd, bytes + written,
                               length - written,
                               (off_t)(offset + written));
        if (count < 0 && errno == EINTR) {
            continue;
        }
        if (count <= 0) {
            return NO;
        }
        written += (NSUInteger)count;
    }
    return YES;
}

static BOOL LCReadAllAt(int fd, unsigned char *bytes,
                        NSUInteger length, uint64_t offset) {
    NSUInteger done = 0;
    while (done < length) {
        ssize_t count = pread(fd, bytes + done,
                              length - done,
                              (off_t)(offset + done));
        if (count < 0 && errno == EINTR) {
            continue;
        }
        if (count <= 0) {
            return NO;
        }
        done += (NSUInteger)count;
    }
    return YES;
}

/// F_FULLFSYNC where the filesystem supports it (plain
/// fsync on iOS does not guarantee the bytes reached
/// storage); fall back to fsync only when the fcntl is
/// not supported, never on a real I/O error.
static BOOL LCSyncFile(int fd) {
#ifdef F_FULLFSYNC
    if (fcntl(fd, F_FULLFSYNC) == 0) {
        return YES;
    }
    if (errno != ENOTSUP && errno != EINVAL &&
        errno != ENOTTY) {
        return NO;
    }
#endif
    return fsync(fd) == 0;
}

BOOL LCUpdaterPatchRPathsAtPath(NSString *path) {
    int fd = open(path.fileSystemRepresentation,
                  O_RDWR | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        return NO;
    }
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) ||
        info.st_size < (off_t)kMachHeader64Size ||
        info.st_size > (off_t)kMaxDylibBytes) {
        close(fd);
        return NO;
    }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)info.st_size];
    unsigned char *bytes = data.mutableBytes;
    if (!LCReadAllAt(fd, bytes, data.length, 0)) {
        close(fd);
        return NO;
    }
    // Collect arm64 slice ranges (thin = whole file).
    uint64_t sliceOffsets[kMaxFatArchs];
    uint64_t sliceSizes[kMaxFatArchs];
    NSUInteger sliceCount = 0;
    uint32_t magic = 0;
    memcpy(&magic, bytes, 4);
    if (magic == kMHMagic64) {
        sliceOffsets[0] = 0;
        sliceSizes[0] = data.length;
        sliceCount = 1;
    } else if (magic == kFatMagic || magic == kFatCigam ||
               magic == kFatMagic64 || magic == kFatCigam64) {
        LCFatArch archs[kMaxFatArchs];
        uint32_t count = LCParseFatArchs(bytes, data.length, magic, archs);
        for (uint32_t i = 0; i < count; i++) {
            if (archs[i].cputype == kCPUTypeARM64) {
                sliceOffsets[sliceCount] = archs[i].offset;
                sliceSizes[sliceCount] = archs[i].size;
                sliceCount++;
            }
        }
        if (sliceCount == 0) {
            close(fd);
            return NO;
        }
    } else {
        close(fd);
        return NO;
    }
    static const char *kRPaths[] = {
        "@executable_path/../../Tweaks",
        "@loader_path",
    };
    // Snapshot each slice's header span before patching
    // the in-memory copy: the span the write-back will
    // cover (header + commands + inserted bytes, bounded
    // by the verified pad). Before writing, the file's
    // current span must still equal the snapshot — a
    // concurrent writer's newer header is never
    // overwritten with the stale copy read above.
    unsigned char *originalSpans[kMaxFatArchs] = {0};
    NSUInteger spanLengths[kMaxFatArchs] = {0};
    BOOL changed = NO;
    BOOL ok = YES;
    for (NSUInteger i = 0; ok && i < sliceCount; i++) {
        uint32_t sizeofcmds = 0;
        memcpy(&sizeofcmds, bytes + sliceOffsets[i] + 20, 4);
        // Two rpaths insert at most 48 + 32 bytes.
        NSUInteger span = kMachHeader64Size + sizeofcmds + 80;
        if (span > sliceSizes[i]) {
            span = (NSUInteger)sliceSizes[i];
        }
        originalSpans[i] = malloc(span);
        if (!originalSpans[i]) {
            ok = NO;
            break;
        }
        memcpy(originalSpans[i], bytes + sliceOffsets[i], span);
        spanLengths[i] = span;
        for (NSUInteger j = 0;
             j < sizeof(kRPaths) / sizeof(kRPaths[0]); j++) {
            int result = LCInsertRPath(bytes, (NSUInteger)sliceOffsets[i],
                                       (NSUInteger)sliceSizes[i], kRPaths[j]);
            if (result < 0) {
                ok = NO;
                break;
            }
            changed = changed || result == 1;
        }
    }
    if (ok && changed) {
        struct stat current;
        ok = fstat(fd, &current) == 0 &&
            current.st_size == info.st_size &&
            current.st_dev == info.st_dev &&
            current.st_ino == info.st_ino;
        // Re-check every slice before writing any: a
        // changed header aborts with the file untouched.
        for (NSUInteger i = 0; ok && i < sliceCount; i++) {
            unsigned char *currentSpan = malloc(spanLengths[i]);
            if (!currentSpan) {
                ok = NO;
                break;
            }
            ok = LCReadAllAt(fd, currentSpan, spanLengths[i],
                             sliceOffsets[i]) &&
                memcmp(currentSpan, originalSpans[i],
                       spanLengths[i]) == 0;
            free(currentSpan);
        }
        // Same inode, header region only: pwrite the
        // whole buffer would also work but needlessly
        // rewrites MBs.
        NSUInteger writtenSlices = 0;
        BOOL writeAttempted = NO;
        for (NSUInteger i = 0; ok && i < sliceCount; i++) {
            writeAttempted = YES;
            uint32_t sizeofcmds = 0;
            memcpy(&sizeofcmds, bytes + sliceOffsets[i] + 20, 4);
            NSUInteger span = kMachHeader64Size + sizeofcmds;
            ok = LCWriteAllAt(fd, bytes + sliceOffsets[i], span,
                              sliceOffsets[i]);
            if (ok) {
                writtenSlices++;
            }
        }
        if (ok) {
            ok = LCSyncFile(fd);
        }
        if (!ok && writeAttempted) {
            // Best-effort restore of every span we may
            // have touched, so a failed write does not
            // strand a half-patched header.
            for (NSUInteger i = 0; i < sliceCount; i++) {
                if (i <= writtenSlices) {
                    (void)LCWriteAllAt(fd, originalSpans[i],
                                       spanLengths[i],
                                       sliceOffsets[i]);
                }
            }
            (void)LCSyncFile(fd);
        }
    }
    for (NSUInteger i = 0; i < sliceCount; i++) {
        free(originalSpans[i]);
    }
    close(fd);
    return ok;
}

// === LCUpdater portable core begin ===
// Plain C, no Foundation: signature page-hash verification. Extracted
// verbatim by the Linux test harness, which supplies CommonCrypto-compatible
// one-shot hash functions backed by OpenSSL.
static bool LCUpdaterPreadAll(int fd, uint64_t offset, void *buffer, size_t length) {
    unsigned char *bytes = (unsigned char *)buffer;
    size_t done = 0;
    while (done < length) {
        if (offset > (uint64_t)LLONG_MAX ||
            done > (size_t)((uint64_t)LLONG_MAX - offset)) {
            return false;
        }
        ssize_t readCount = pread(fd, bytes + done, length - done, (off_t)(offset + done));
        if (readCount < 0 && errno == EINTR) {
            continue;
        }
        if (readCount <= 0) {
            return false;
        }
        done += (size_t)readCount;
    }
    return true;
}

// User-space CodeDirectory page-hash verification.
//
// F_ADDFILESIGS_RETURN only attaches the signature blob to the vnode after
// checking the blob is self-consistent; the kernel validates code page
// hashes lazily, on page fault, and F_CHECK_LV only evaluates Library
// Validation. A signed executable with one flipped __TEXT byte — or a new
// signature blob written over old code by an interrupted re-sign — therefore
// passes kernel attachment and is only SIGKILLed at launch. Because this
// result gates keep-count-0 auto-deletion of the archived IPA (the user's
// only rollback copy), attachment alone is not sufficient evidence: every
// code page is hashed here, through the same file descriptor, and compared
// against every CodeDirectory in the signature SuperBlob before the kernel
// is asked to attach anything.
//
// Everything fails closed. A false reject only means the archived IPA is
// kept; a false accept deletes the only copy of a broken app. Special slots
// (Info.plist, entitlements, ...) are not verified: they hash bundle
// resources, not executable pages, and launchability is what is being
// proven. Authenticating the CodeDirectory itself (CMS signature, Library
// Validation) remains the kernel's job below; this layer proves the pages
// on disk are the pages the CodeDirectory describes.

static const uint32_t kCSSuperBlobMagic = 0xfade0cc0;
static const uint32_t kCSCodeDirectoryMagic = 0xfade0c02;
static const uint32_t kCSSlotCodeDirectory = 0;
static const uint32_t kCSSlotAlternateCodeDirectories = 0x1000;
static const uint32_t kCSSlotSignature = 0x10000;
static const uint32_t kCSMaxSignatureBlobBytes = 40 * 1024 * 1024;
static const uint32_t kCSMaxSuperBlobEntries = 64;

static uint32_t LCReadBE32(const unsigned char *bytes, size_t offset) {
    return ((uint32_t)bytes[offset] << 24) |
           ((uint32_t)bytes[offset + 1] << 16) |
           ((uint32_t)bytes[offset + 2] << 8) |
           (uint32_t)bytes[offset + 3];
}

static uint64_t LCReadBE64(const unsigned char *bytes, size_t offset) {
    return ((uint64_t)LCReadBE32(bytes, offset) << 32) |
           (uint64_t)LCReadBE32(bytes, offset + 4);
}

// CodeDirectory hash types (cs_blobs.h): 1 SHA-1, 2 SHA-256, 3 SHA-256
// truncated to 20 bytes, 4 SHA-384, 5 SHA-512. The stored slot length must
// match the type exactly; anything else is not a CodeDirectory we can trust.
static bool LCUpdaterHashTypeLengths(uint8_t hashType,
                                     size_t *outDigestLength,
                                     size_t *outStoredLength) {
    switch (hashType) {
        case 1:
            *outDigestLength = CC_SHA1_DIGEST_LENGTH;
            *outStoredLength = CC_SHA1_DIGEST_LENGTH;
            return true;
        case 2:
            *outDigestLength = CC_SHA256_DIGEST_LENGTH;
            *outStoredLength = CC_SHA256_DIGEST_LENGTH;
            return true;
        case 3:
            *outDigestLength = CC_SHA256_DIGEST_LENGTH;
            *outStoredLength = 20;
            return true;
        case 4:
            *outDigestLength = CC_SHA384_DIGEST_LENGTH;
            *outStoredLength = CC_SHA384_DIGEST_LENGTH;
            return true;
        case 5:
            *outDigestLength = CC_SHA512_DIGEST_LENGTH;
            *outStoredLength = CC_SHA512_DIGEST_LENGTH;
            return true;
        default:
            return false;
    }
}

// Caller must have validated hashType with LCUpdaterHashTypeLengths; length
// is at most one page (256 KiB by the pageSize cap below), so the CC_LONG
// truncation cannot bite.
static void LCUpdaterHashPage(uint8_t hashType,
                              const unsigned char *data,
                              size_t length,
                              unsigned char *outDigest) {
    switch (hashType) {
        case 1:
            CC_SHA1(data, (CC_LONG)length, outDigest);
            break;
        case 4:
            CC_SHA384(data, (CC_LONG)length, outDigest);
            break;
        case 5:
            CC_SHA512(data, (CC_LONG)length, outDigest);
            break;
        default:
            CC_SHA256(data, (CC_LONG)length, outDigest);
            break;
    }
}

static bool LCUpdaterVerifyCodeDirectoryPages(int fd,
                                              uint64_t sliceOffset,
                                              uint64_t sliceSize,
                                              uint32_t signatureOffset,
                                              const unsigned char *codeDirectory,
                                              size_t availableLength,
                                              uint64_t *outCodeLimit,
                                              uint8_t *outHashType) {
    // CodeDirectory header (cs_blobs.h CS_CodeDirectory), all big-endian:
    //   0 magic, 4 length, 8 version, 12 flags, 16 hashOffset,
    //   20 identOffset, 24 nSpecialSlots, 28 nCodeSlots, 32 codeLimit,
    //   36 hashSize, 37 hashType, 38 platform, 39 pageSize (log2),
    //   40 spare2, 44 scatterOffset (version >= 0x20100),
    //   48 teamOffset (0x20200), 52 spare3, 56 codeLimit64 (0x20300).
    if (availableLength < 44 ||
        LCReadBE32(codeDirectory, 0) != kCSCodeDirectoryMagic) {
        return false;
    }
    uint32_t length = LCReadBE32(codeDirectory, 4);
    uint32_t version = LCReadBE32(codeDirectory, 8);
    uint32_t hashOffset = LCReadBE32(codeDirectory, 16);
    uint32_t nSpecialSlots = LCReadBE32(codeDirectory, 24);
    uint32_t nCodeSlots = LCReadBE32(codeDirectory, 28);
    uint32_t codeLimit32 = LCReadBE32(codeDirectory, 32);
    uint8_t hashSize = codeDirectory[36];
    uint8_t hashType = codeDirectory[37];
    uint8_t pageSizeLog2 = codeDirectory[39];
    if (length < 44 || (uint64_t)length > (uint64_t)availableLength) {
        return false;
    }
    // Header size by version (cs_blobs.h): 0x20100 adds
    // scatterOffset (48), 0x20200 teamOffset (52), 0x20300
    // spare3 + codeLimit64 (64), 0x20400 execSeg fields
    // (88), 0x20500 runtime + preEncryptOffset (96). Hash
    // slots and ident/team strings must start after the
    // header the version declares — a hashOffset computed
    // against the 44-byte base can land inside the
    // codeLimit64/execSeg fields of a newer directory.
    uint32_t headerSize = 44;
    if (version >= 0x20500) {
        headerSize = 96;
    } else if (version >= 0x20400) {
        headerSize = 88;
    } else if (version >= 0x20300) {
        headerSize = 64;
    } else if (version >= 0x20200) {
        headerSize = 52;
    } else if (version >= 0x20100) {
        headerSize = 48;
    }
    if (length < headerSize) {
        return false;
    }
    if (version >= 0x20100) {
        // Scattered coverage hashes disjoint ranges instead of one prefix;
        // it is not verified here, so fail closed rather than guess.
        if (LCReadBE32(codeDirectory, 44) != 0) {
            return false;
        }
    }
    uint64_t codeLimit = codeLimit32;
    if (version >= 0x20300) {
        uint64_t codeLimit64 = LCReadBE64(codeDirectory, 56);
        if (codeLimit64 != 0) {
            codeLimit = codeLimit64;
        }
    }
    size_t digestLength = 0;
    size_t storedLength = 0;
    if (!LCUpdaterHashTypeLengths(hashType, &digestLength, &storedLength) ||
        (size_t)hashSize != storedLength) {
        return false;
    }
    if (pageSizeLog2 < 10 || pageSizeLog2 > 18) {
        return false;
    }
    uint64_t pageSize = (uint64_t)1 << pageSizeLog2;
    // Coverage must be a nonempty prefix of the slice reaching at least the
    // signature blob. A codeLimit short of LC_CODE_SIGNATURE.dataoff leaves
    // segments outside the signed region; dyld rejects such images at load
    // even though kernel attachment succeeds.
    if (codeLimit == 0 || codeLimit > sliceSize ||
        codeLimit < (uint64_t)signatureOffset) {
        return false;
    }
    if ((uint64_t)nCodeSlots != (codeLimit + pageSize - 1) / pageSize) {
        return false;
    }
    // Hash slots: special slots sit immediately before hashOffset, code
    // slots start at hashOffset. Neither may overlap the header or run past
    // the CodeDirectory.
    if (nSpecialSlots > 4096) {
        return false;
    }
    uint64_t specialBytes = (uint64_t)nSpecialSlots * hashSize;
    uint64_t codeBytes = (uint64_t)nCodeSlots * hashSize;
    if ((uint64_t)hashOffset < specialBytes + headerSize ||
        (uint64_t)hashOffset > (uint64_t)length ||
        codeBytes > (uint64_t)length - (uint64_t)hashOffset) {
        return false;
    }
    // Ident/team strings live between the header and the
    // special slots, NUL-terminated inside the directory.
    // A string offset into the header or the hash slots is
    // a directory the kernel reads differently than we do.
    uint32_t identOffset = LCReadBE32(codeDirectory, 20);
    uint32_t teamOffset = version >= 0x20200
        ? LCReadBE32(codeDirectory, 48) : 0;
    uint64_t stringsEnd = (uint64_t)hashOffset - specialBytes;
    const uint32_t stringOffsets[2] = {identOffset, teamOffset};
    for (int s = 0; s < 2; s++) {
        uint32_t stringOffset = stringOffsets[s];
        if (stringOffset == 0) {
            continue;
        }
        if (stringOffset < headerSize ||
            (uint64_t)stringOffset >= stringsEnd ||
            memchr(codeDirectory + stringOffset, '\0',
                   (size_t)(stringsEnd - stringOffset)) == NULL) {
            return false;
        }
    }
    unsigned char *page = malloc((size_t)pageSize);
    if (!page) {
        return false;
    }
    bool ok = true;
    for (uint32_t i = 0; i < nCodeSlots && ok; i++) {
        uint64_t pageStart = (uint64_t)i * pageSize;
        uint64_t remaining = codeLimit - pageStart;
        size_t pageLength = (size_t)(remaining < pageSize ? remaining : pageSize);
        unsigned char digest[CC_SHA512_DIGEST_LENGTH];
        ok = LCUpdaterPreadAll(fd, sliceOffset + pageStart, page, pageLength);
        if (ok) {
            LCUpdaterHashPage(hashType, page, pageLength, digest);
            const unsigned char *slot =
                codeDirectory + hashOffset + (size_t)i * hashSize;
            ok = memcmp(digest, slot, hashSize) == 0;
        }
    }
    free(page);
    if (ok) {
        *outCodeLimit = codeLimit;
        *outHashType = hashType;
    }
    return ok;
}

static bool LCUpdaterVerifySignaturePageHashes(int fd,
                                               uint64_t sliceOffset,
                                               uint64_t sliceSize,
                                               uint32_t signatureOffset,
                                               uint32_t signatureSize,
                                               uint64_t *outCodeLimit) {
    // SuperBlob (cs_blobs.h CS_SuperBlob), big-endian: 0 magic, 4 length,
    // 8 count, then count index entries of {type, offset}. Every primary
    // and alternate CodeDirectory present must verify: the kernel may
    // attach any of them, so an unverified one is a hole.
    if (signatureSize < 12 || signatureSize > kCSMaxSignatureBlobBytes) {
        return false;
    }
    unsigned char *blob = malloc(signatureSize);
    if (!blob) {
        return false;
    }
    bool ok = LCUpdaterPreadAll(fd, sliceOffset + signatureOffset, blob, signatureSize);
    uint64_t codeLimit = 0;
    bool foundCodeDirectory = false;
    bool foundPrimary = false;
    bool foundStrongHash = false;
    if (ok) {
        uint32_t superLength = LCReadBE32(blob, 4);
        uint32_t count = LCReadBE32(blob, 8);
        ok = LCReadBE32(blob, 0) == kCSSuperBlobMagic &&
             superLength >= 12 && superLength <= signatureSize &&
             count > 0 && count <= kCSMaxSuperBlobEntries &&
             (uint64_t)12 + (uint64_t)count * 8 <= (uint64_t)superLength;
        // Every entry is a CS_Blob {magic, length} placed
        // after the index, inside the SuperBlob, not
        // overlapping another entry, with a unique type.
        // An entry aliasing the index or another blob is
        // read differently by the kernel than by us.
        uint32_t entryTypes[kCSMaxSuperBlobEntries];
        uint32_t entryOffsets[kCSMaxSuperBlobEntries];
        uint32_t entryLengths[kCSMaxSuperBlobEntries];
        uint32_t indexEnd = 12 + count * 8;
        for (uint32_t i = 0; ok && i < count; i++) {
            uint32_t type = LCReadBE32(blob, 12 + (size_t)i * 8);
            uint32_t offset = LCReadBE32(blob, 16 + (size_t)i * 8);
            if (offset < indexEnd || offset > superLength ||
                superLength - offset < 8) {
                ok = false;
                break;
            }
            uint32_t blobLength = LCReadBE32(blob, offset + 4);
            if (blobLength < 8 ||
                blobLength > superLength - offset) {
                ok = false;
                break;
            }
            for (uint32_t j = 0; j < i; j++) {
                if (entryTypes[j] == type ||
                    (offset < entryOffsets[j] + entryLengths[j] &&
                     entryOffsets[j] < offset + blobLength)) {
                    ok = false;
                    break;
                }
            }
            entryTypes[i] = type;
            entryOffsets[i] = offset;
            entryLengths[i] = blobLength;
        }
        for (uint32_t i = 0; ok && i < count; i++) {
            uint32_t type = entryTypes[i];
            uint32_t offset = entryOffsets[i];
            bool isCodeDirectory = type == kCSSlotCodeDirectory ||
                (type >= kCSSlotAlternateCodeDirectories && type < kCSSlotSignature);
            if (!isCodeDirectory) {
                continue;
            }
            uint64_t entryCodeLimit = 0;
            uint8_t entryHashType = 0;
            ok = LCUpdaterVerifyCodeDirectoryPages(fd, sliceOffset, sliceSize,
                                                   signatureOffset,
                                                   blob + offset,
                                                   entryLengths[i],
                                                   &entryCodeLimit,
                                                   &entryHashType);
            if (!ok) {
                break;
            }
            if (type == kCSSlotCodeDirectory) {
                foundPrimary = true;
            }
            if (entryHashType != 1) {
                foundStrongHash = true;
            }
            if (!foundCodeDirectory) {
                codeLimit = entryCodeLimit;
                foundCodeDirectory = true;
            } else if (entryCodeLimit != codeLimit) {
                // CodeDirectories disagreeing on coverage: the kernel may
                // attach any of them, so none can be trusted alone.
                ok = false;
            }
        }
        // An alternate-only SuperBlob (no primary slot 0)
        // and a SHA-1-only signature are not signatures
        // current dyld/kernel accept, however consistent
        // their page hashes are.
        ok = ok && foundPrimary && foundStrongHash;
    }
    free(blob);
    if (ok && foundCodeDirectory) {
        *outCodeLimit = codeLimit;
        return true;
    }
    return false;
}

// F_ADDFILESIGS_RETURN writes a signature-coverage end offset back into
// fs_file_start ("return end offset in structure on success", xnu fcntl.h);
// dyld stores it as the covered code length and rejects segments extending
// past it. The exact reported value is not documented: it may be the
// CodeDirectory codeLimit, that value rounded up to a page boundary, the
// end of the signature blob, or an absolute file offset rather than a
// slice-relative one. Requiring exact equality with codeLimit (or
// sliceOffset + codeLimit) was an unverified assumption about those
// semantics, made in the same change after which macOS CI false-rejected
// every legitimately signed executable — fat /bin/ls, a thin ad-hoc-signed
// binary, and a bundle copy — all of which passed kernel attachment before
// the check existed. The Mach-O tests now print the actual write-back
// value next to codeLimit so the semantics are visible in the CI log.
//
// Accept any reported coverage reaching at least the verified codeLimit;
// reject only provably short coverage. This does not reopen
// short-coverage acceptance: a CodeDirectory whose codeLimit falls short
// of LC_CODE_SIGNATURE.dataoff is rejected before the kernel is consulted,
// and every CodeDirectory in the SuperBlob must verify page by page with
// the same codeLimit, so the kernel cannot attach a shorter-coverage
// directory than the one verified here. The write-back check is defense in
// depth against the kernel reporting coverage shorter than what was
// verified, not the primary short-coverage gate.
static bool LCUpdaterCoverageEndCoversCodeLimit(uint64_t coverageEnd,
                                                uint64_t codeLimit) {
    return coverageEnd >= codeLimit;
}
// === LCUpdater portable core end ===

static BOOL LCUpdaterKernelAcceptsCodeSignature(int fd,
                                                uint64_t sliceOffset,
                                                uint32_t signatureOffset,
                                                uint32_t signatureSize,
                                                uint64_t codeLimit) {
    fsignatures_t signatures;
    memset(&signatures, 0, sizeof(signatures));
    signatures.fs_file_start = (off_t)sliceOffset;
    signatures.fs_blob_start = (void *)(uintptr_t)signatureOffset;
    signatures.fs_blob_size = (size_t)signatureSize;
    if (fcntl(fd, F_ADDFILESIGS_RETURN, &signatures) == -1) {
        return NO;
    }
    // The kernel must not report coverage shorter than the codeLimit whose
    // pages were verified above; see LCUpdaterCoverageEndCoversCodeLimit.
    if (signatures.fs_file_start < 0 ||
        !LCUpdaterCoverageEndCoversCodeLimit((uint64_t)signatures.fs_file_start,
                                             codeLimit)) {
        return NO;
    }

    char messageBuffer[512];
    memset(messageBuffer, 0, sizeof(messageBuffer));
    fchecklv_t checkInfo;
    memset(&checkInfo, 0, sizeof(checkInfo));
    checkInfo.lv_file_start = (off_t)sliceOffset;
    checkInfo.lv_error_message_size = sizeof(messageBuffer);
    checkInfo.lv_error_message = messageBuffer;
    return fcntl(fd, F_CHECK_LV, &checkInfo) == 0;
}

static BOOL LCUpdaterFileSliceHasValidCodeSignature(int fd,
                                                    uint64_t sliceOffset,
                                                    uint64_t sliceSize,
                                                    uint32_t expectedFileType,
                                                    BOOL kernelCheck) {
    if (sliceSize < kMachHeader64Size) {
        return NO;
    }
    unsigned char header[32];
    if (!LCUpdaterPreadAll(fd, sliceOffset, header, sizeof(header))) {
        return NO;
    }
    uint32_t magic = 0;
    memcpy(&magic, header, sizeof(magic));
    if (magic != kMHMagic64) {
        return NO; // arm64 Mach-O is little-endian
    }
    uint32_t cputype = 0;
    uint32_t cpusubtype = 0;
    uint32_t filetype = 0;
    uint32_t ncmds = 0;
    uint32_t sizeofcmds = 0;
    if (!LCReadU32(header, sizeof(header), 4, NO, &cputype) ||
        !LCReadU32(header, sizeof(header), 8, NO, &cpusubtype) ||
        !LCReadU32(header, sizeof(header), 12, NO, &filetype) ||
        !LCReadU32(header, sizeof(header), 16, NO, &ncmds) ||
        !LCReadU32(header, sizeof(header), 20, NO, &sizeofcmds) ||
        cputype != kCPUTypeARM64 ||
        !LCArm64SubtypeIsKnown(cpusubtype) ||
        filetype != expectedFileType ||
        ncmds == 0 || ncmds > kMaxLoadCommands ||
        sizeofcmds < 8 || sizeofcmds > kMaxLoadCommandBytes ||
        (uint64_t)sizeofcmds > sliceSize - kMachHeader64Size) {
        return NO;
    }
    NSUInteger prefixLength = (NSUInteger)kMachHeader64Size + (NSUInteger)sizeofcmds;
    unsigned char *prefix = malloc(prefixLength);
    if (!prefix) {
        return NO;
    }
    BOOL ok = LCUpdaterPreadAll(fd, sliceOffset, prefix, prefixLength);
    LCUpdaterMachOCodeSignature signature;
    memset(&signature, 0, sizeof(signature));
    if (ok) {
        // Full offset validation, segment required: a
        // segment/section/linkedit range past the slice is
        // a truncated or corrupt image dyld rejects at
        // load, however valid its signature blob looks.
        ok = LCValidateLoadCommands(prefix, prefixLength,
                                    sliceSize, YES) &&
             LCUpdaterSnapshotParsesArm64SliceSignature(prefix,
                                                        prefixLength,
                                                        sliceOffset,
                                                        sliceSize,
                                                        &signature);
    }
    free(prefix);
    uint64_t codeLimit = 0;
    return ok &&
           LCUpdaterVerifySignaturePageHashes(fd, sliceOffset, sliceSize,
                                              signature.signatureOffset,
                                              signature.signatureSize,
                                              &codeLimit) &&
           (!kernelCheck ||
            LCUpdaterKernelAcceptsCodeSignature(fd, sliceOffset,
                                                signature.signatureOffset,
                                                signature.signatureSize,
                                                codeLimit));
}

static BOOL LCUpdaterFileDescriptorHasValidCodeSignature(int fd,
                                                         uint32_t expectedFileType,
                                                         BOOL kernelCheck,
                                                         uint64_t maxFileSize) {
    struct stat info;
    BOOL result = NO;
    if (fstat(fd, &info) == 0 && S_ISREG(info.st_mode) &&
        info.st_size >= (off_t)kMachHeader64Size &&
        (maxFileSize == 0 || (uint64_t)info.st_size <= maxFileSize)) {
        uint64_t fileSize = (uint64_t)info.st_size;
        unsigned char prefix[8];
        if (LCUpdaterPreadAll(fd, 0, prefix, sizeof(prefix))) {
            uint32_t magic = 0;
            memcpy(&magic, prefix, sizeof(magic));
            if (magic == kMHMagic64) {
                result = LCUpdaterFileSliceHasValidCodeSignature(
                    fd, 0, fileSize, expectedFileType, kernelCheck);
            } else if (magic == kFatMagic || magic == kFatCigam ||
                       magic == kFatMagic64 || magic == kFatCigam64) {
                BOOL swap = (magic == kFatCigam || magic == kFatCigam64);
                BOOL isFat64 = (magic == kFatMagic64 || magic == kFatCigam64);
                uint32_t count = 0;
                if (LCReadU32(prefix, sizeof(prefix), 4, swap, &count) &&
                    count > 0 && count <= kMaxFatArchs) {
                    NSUInteger archSize = isFat64 ? 32 : 20;
                    NSUInteger headerSize = 8 + (NSUInteger)count * archSize;
                    unsigned char *header = malloc(headerSize);
                    // Same strict table validation as the
                    // in-memory parser: slices clear of the
                    // header, aligned, non-overlapping.
                    // LCParseFatArchs reads only the table
                    // area of `header`; bounds are judged
                    // against the real file size.
                    if (header &&
                        LCUpdaterPreadAll(fd, 0, header, headerSize)) {
                        LCFatArch archs[kMaxFatArchs];
                        uint32_t parsed = LCParseFatArchs(
                            header, (NSUInteger)fileSize, magic, archs);
                        NSUInteger checked = 0;
                        BOOL allValid = parsed == count;
                        for (uint32_t i = 0; i < parsed && allValid; i++) {
                            if (archs[i].cputype != kCPUTypeARM64) {
                                continue;
                            }
                            checked++;
                            if (!LCUpdaterFileSliceHasValidCodeSignature(
                                    fd, archs[i].offset, archs[i].size,
                                    expectedFileType, kernelCheck)) {
                                allValid = NO;
                            }
                        }
                        result = allValid && checked > 0;
                    }
                    free(header);
                }
            }
        }
    }
    return result;
}

static BOOL LCUpdaterFileHasValidCodeSignatureOfType(NSString *path,
                                                     uint32_t expectedFileType,
                                                     BOOL kernelCheck,
                                                     uint64_t maxFileSize) {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) {
        return NO;
    }
    int fd = open(path.fileSystemRepresentation,
                  O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        return NO;
    }
    BOOL result = LCUpdaterFileDescriptorHasValidCodeSignature(
        fd, expectedFileType, kernelCheck, maxFileSize);
    close(fd);
    return result;
}

BOOL LCUpdaterFileHasValidCodeSignature(NSString *path) {
    return LCUpdaterFileHasValidCodeSignatureOfType(path, kMHExecutable,
                                                    YES, 0);
}

BOOL LCUpdaterFileHasValidDylibCodeSignature(NSString *path) {
    // No kernel attachment / Library Validation: see the header.
    // The size ceiling matches LCUpdaterDataIsMachODylib, the
    // check this one strengthens after signing.
    return LCUpdaterFileHasValidCodeSignatureOfType(path, kMHDylib,
                                                    NO, kMaxDylibBytes);
}

BOOL LCUpdaterFileDescriptorHasValidDylibCodeSignature(int fd) {
    if (fd < 0) {
        return NO;
    }
    return LCUpdaterFileDescriptorHasValidCodeSignature(
        fd, kMHDylib, NO, kMaxDylibBytes);
}

static BOOL LCUpdaterPathComponentIsSafe(NSString *component) {
    if (![component isKindOfClass:[NSString class]] || component.length == 0 ||
        [component isEqualToString:@"."] || [component isEqualToString:@".."] ||
        [component rangeOfString:@"/"].location != NSNotFound) {
        return NO;
    }
    for (NSUInteger i = 0; i < component.length; i++) {
        if ([component characterAtIndex:i] == 0) {
            return NO;
        }
    }
    const char *name = component.fileSystemRepresentation;
    return name && name[0] != '\0' && strlen(name) <= NAME_MAX;
}

static BOOL LCUpdaterPathIsStrictDescendant(const char *candidate, const char *directory) {
    if (!candidate || !directory || !candidate[0] || !directory[0]) {
        return NO;
    }
    size_t directoryLength = strlen(directory);
    if (strcmp(candidate, directory) == 0) {
        return NO;
    }
    if (strncmp(candidate, directory, directoryLength) != 0) {
        return NO;
    }
    return directory[directoryLength - 1] == '/' || candidate[directoryLength] == '/';
}

BOOL LCUpdaterBundleMainExecutableIsValidAtDirectoryFD(int bundleDirectoryFD,
                                                       NSString *executableName) {
    if (bundleDirectoryFD < 0 || !LCUpdaterPathComponentIsSafe(executableName)) {
        return NO;
    }
    struct stat bundleStat;
    if (fstat(bundleDirectoryFD, &bundleStat) != 0 || !S_ISDIR(bundleStat.st_mode)) {
        return NO;
    }
    char bundlePath[MAXPATHLEN];
    if (fcntl(bundleDirectoryFD, F_GETPATH, bundlePath) != 0) {
        return NO;
    }
    int executableFd = openat(bundleDirectoryFD, executableName.fileSystemRepresentation,
                              O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    BOOL valid = NO;
    if (executableFd >= 0) {
        struct stat executableStat;
        struct stat entryStat;
        char executablePath[MAXPATHLEN];
        memset(&executableStat, 0, sizeof(executableStat));
        memset(&entryStat, 0, sizeof(entryStat));
        BOOL regularAndStable =
            fstat(executableFd, &executableStat) == 0 &&
            S_ISREG(executableStat.st_mode) &&
            fstatat(bundleDirectoryFD, executableName.fileSystemRepresentation,
                    &entryStat, AT_SYMLINK_NOFOLLOW) == 0 &&
            S_ISREG(entryStat.st_mode) &&
            entryStat.st_dev == executableStat.st_dev &&
            entryStat.st_ino == executableStat.st_ino &&
            fcntl(executableFd, F_GETPATH, executablePath) == 0 &&
            LCUpdaterPathIsStrictDescendant(executablePath, bundlePath);
        if (regularAndStable) {
            valid = LCUpdaterFileDescriptorHasValidCodeSignature(
                executableFd, kMHExecutable, YES, 0);
        }
        close(executableFd);
    }
    return valid;
}

BOOL LCUpdaterBundleMainExecutableIsValid(NSString *applicationsRoot,
                                          NSString *bundleName,
                                          NSString *executableName) {
    if (![applicationsRoot isKindOfClass:[NSString class]] || applicationsRoot.length == 0 ||
        !LCUpdaterPathComponentIsSafe(bundleName) ||
        !LCUpdaterPathComponentIsSafe(executableName)) {
        return NO;
    }
    const char *rootFileSystemPath = applicationsRoot.fileSystemRepresentation;
    char canonicalRoot[PATH_MAX];
    if (!rootFileSystemPath || !rootFileSystemPath[0] ||
        !realpath(rootFileSystemPath, canonicalRoot)) {
        return NO;
    }
    struct stat rootStat;
    if (lstat(canonicalRoot, &rootStat) != 0 || !S_ISDIR(rootStat.st_mode)) {
        return NO;
    }

    int rootFd = open(canonicalRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (rootFd < 0) {
        return NO;
    }
    char resolvedRoot[MAXPATHLEN];
    BOOL rootPathOK = fcntl(rootFd, F_GETPATH, resolvedRoot) == 0 &&
        strcmp(resolvedRoot, canonicalRoot) == 0;
    int bundleFd = rootPathOK
        ? openat(rootFd, bundleName.fileSystemRepresentation,
                 O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        : -1;
    close(rootFd);
    if (bundleFd < 0) {
        return NO;
    }

    char bundlePath[MAXPATHLEN];
    BOOL bundlePathOK = fcntl(bundleFd, F_GETPATH, bundlePath) == 0 &&
        LCUpdaterPathIsStrictDescendant(bundlePath, canonicalRoot);
    BOOL valid = bundlePathOK &&
        LCUpdaterBundleMainExecutableIsValidAtDirectoryFD(bundleFd, executableName);
    close(bundleFd);
    return valid;
}
