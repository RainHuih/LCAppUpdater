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
static const uint32_t kMaxFatArchs = 64;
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

/// Well-formed load-command chain: ncmds/sizeofcmds in
/// bounds, every cmdsize >= 8 and 4-aligned, the chain
/// ending exactly at
/// header+sizeofcmds. A 32-byte header alone (ncmds=0 or
/// a chain running off the slice) is not a dylib dyld
/// could load, whatever its magic/cpu/filetype say.
static BOOL LCLoadCommandsAreWellFormed(const unsigned char *bytes,
                                        NSUInteger length,
                                        BOOL swap,
                                        BOOL requireSegment) {
    uint32_t ncmds = 0;
    uint32_t sizeofcmds = 0;
    if (length < kMachHeader64Size ||
        !LCReadU32(bytes, length, 16, swap, &ncmds) ||
        !LCReadU32(bytes, length, 20, swap, &sizeofcmds) ||
        ncmds == 0 || ncmds > kMaxLoadCommands ||
        sizeofcmds < 8 || sizeofcmds > kMaxLoadCommandBytes ||
        (uint64_t)sizeofcmds > (uint64_t)length - kMachHeader64Size) {
        return NO;
    }
    uint32_t cmdOffset = kMachHeader64Size;
    uint32_t commandsEnd = kMachHeader64Size + sizeofcmds;
    BOOL sawSegment = NO;
    for (uint32_t i = 0; i < ncmds; i++) {
        if (cmdOffset > commandsEnd || commandsEnd - cmdOffset < 8) {
            return NO;
        }
        uint32_t cmd = 0;
        uint32_t cmdsize = 0;
        if (!LCReadU32(bytes, length, cmdOffset, swap, &cmd) ||
            !LCReadU32(bytes, length, cmdOffset + 4, swap, &cmdsize) ||
            cmdsize < 8 || (cmdsize & 3u) != 0 ||
            cmdsize > commandsEnd - cmdOffset) {
            return NO;
        }
        if (cmd == kLCSegment64) {
            if (cmdsize < 72) { // sizeof(segment_command_64)
                return NO;
            }
            // Segment file range must lie inside the slice:
            // a truncated download keeps a valid header and
            // load-command chain while __LINKEDIT runs past
            // EOF (dyld: "extends beyond end of file").
            // 4-alignment (not 8) because LiveContainer's
            // LCPatchAddRPath writes LC_RPATH cmdsize 44/28;
            // dyld loads those, so rejecting them broke
            // self-update rpath-verify on device 2026-12-27
            // (ncmds 29 sizeofcmds 4616 macho 0).
            uint32_t fileoffLo = 0, fileoffHi = 0;
            uint32_t filesizeLo = 0, filesizeHi = 0;
            if (!LCReadU32(bytes, length, cmdOffset + 40, swap, &fileoffLo) ||
                !LCReadU32(bytes, length, cmdOffset + 44, swap, &fileoffHi) ||
                !LCReadU32(bytes, length, cmdOffset + 48, swap, &filesizeLo) ||
                !LCReadU32(bytes, length, cmdOffset + 52, swap, &filesizeHi)) {
                return NO;
            }
            uint64_t fileoff = swap ? (((uint64_t)fileoffLo << 32) | fileoffHi)
                                    : (((uint64_t)fileoffHi << 32) | fileoffLo);
            uint64_t filesize = swap ? (((uint64_t)filesizeLo << 32) | filesizeHi)
                                     : (((uint64_t)filesizeHi << 32) | filesizeLo);
            if (filesize > 0 &&
                (fileoff > length || filesize > (uint64_t)length - fileoff)) {
                return NO;
            }
            sawSegment = YES;
        }
        cmdOffset += cmdsize;
    }
    return cmdOffset == commandsEnd &&
        (!requireSegment || sawSegment);
}

typedef struct {
    uint32_t cputype;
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
        uint32_t align = 0;
        uint64_t sliceOffset = 0;
        uint64_t sliceSize = 0;
        if (!LCReadU32(bytes, length, offset, swap, &cputype)) {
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
    BOOL swap = NO;
    if (magic == kMHMagic64) {
        swap = NO;
    } else if (magic == kMHCigam64) {
        swap = YES;
    } else {
        return NO;
    }
    uint32_t cputype = 0;
    uint32_t filetype = 0;
    if (!LCReadU32(bytes, length, 4, swap, &cputype) ||
        !LCReadU32(bytes, length, 12, swap, &filetype)) {
        return NO;
    }
    return cputype == kCPUTypeARM64 && filetype == kMHDylib &&
        LCLoadCommandsAreWellFormed(bytes, length, swap, YES);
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
    for (uint32_t i = 0; i < count; i++) {
        if (archs[i].cputype == kCPUTypeARM64 &&
            LCDataLooksLikeArm64DylibSlice(
                bytes + (NSUInteger)archs[i].offset,
                (NSUInteger)archs[i].size)) {
            return YES;
        }
    }
    return NO;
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
    if (magic == kMHMagic64 || magic == kMHCigam64) {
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
    BOOL swap = NO;
    if (magic == kMHMagic64) {
        swap = NO;
    } else if (magic == kMHCigam64) {
        swap = YES;
    } else {
        return NO;
    }
    uint32_t cputype = 0;
    uint32_t ncmds = 0;
    uint32_t sizeofcmds = 0;
    if (!LCReadU32(bytes, available, 4, swap, &cputype) ||
        !LCReadU32(bytes, available, 16, swap, &ncmds) ||
        !LCReadU32(bytes, available, 20, swap, &sizeofcmds) ||
        cputype != kCPUTypeARM64) {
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
        if (!LCReadU32(bytes, available, cmdOffset, swap, &cmd) ||
            !LCReadU32(bytes, available, cmdOffset + 4, swap, &cmdsize)) {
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
            if (!LCReadU32(bytes, available, cmdOffset + 8, swap, &dataOffset) ||
                !LCReadU32(bytes, available, cmdOffset + 12, swap, &dataSize) ||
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

    if (magic == kMHMagic64 || magic == kMHCigam64) {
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


static const uint32_t kLCRPath = 0x8000001c; // LC_REQ_DYLD | LC_RPATH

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
    // First real data byte after the commands: zero pad
    // alone is not proof (zero-filled section data can sit
    // right behind the commands; review B3 2026-12-27).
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
        if (cmd == 0x19 && cmdsize >= 72) { // LC_SEGMENT_64
            uint64_t fileoff = 0, filesize = 0;
            uint32_t nsects = 0;
            memcpy(&fileoff, slice + cmdOffset + 40, 8);
            memcpy(&filesize, slice + cmdOffset + 48, 8);
            memcpy(&nsects, slice + cmdOffset + 64, 4);
            if (filesize > 0 && fileoff > commandsEnd &&
                fileoff < minDataOffset) {
                minDataOffset = fileoff;
            }
            for (uint32_t sec = 0; sec < nsects; sec++) {
                uint64_t secOff = cmdOffset + 72 + (uint64_t)sec * 80;
                if (secOff + 80 > cmdOffset + cmdsize) break;
                uint32_t offset = 0;
                uint64_t size = 0;
                memcpy(&size, slice + secOff + 40, 8);
                memcpy(&offset, slice + secOff + 48, 4);
                if (size > 0 && offset > commandsEnd &&
                    offset < minDataOffset) {
                    minDataOffset = offset;
                }
            }
        } else if ((cmd == 0x1d || cmd == 0x26 || cmd == 0x29 ||
                    cmd == 0x2b || cmd == 0x2c ||
                    cmd == 0x80000022u || cmd == 0x80000033u) &&
                   cmdsize >= 16) { // linkedit-data cmds
            uint32_t dataoff = 0, datasize = 0;
            memcpy(&dataoff, slice + cmdOffset + 8, 4);
            memcpy(&datasize, slice + cmdOffset + 12, 4);
            if (datasize > 0 && dataoff > commandsEnd &&
                dataoff < minDataOffset) {
                minDataOffset = dataoff;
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
    NSUInteger done = 0;
    while (done < data.length) {
        ssize_t count = pread(fd, bytes + done, data.length - done, (off_t)done);
        if (count < 0 && errno == EINTR) {
            continue;
        }
        if (count <= 0) {
            close(fd);
            return NO;
        }
        done += (NSUInteger)count;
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
    BOOL changed = NO;
    for (NSUInteger i = 0; i < sliceCount; i++) {
        for (NSUInteger j = 0; j < sizeof(kRPaths) / sizeof(kRPaths[0]); j++) {
            int result = LCInsertRPath(bytes, (NSUInteger)sliceOffsets[i],
                                       (NSUInteger)sliceSizes[i], kRPaths[j]);
            if (result < 0) {
                close(fd);
                return NO;
            }
            changed = changed || result == 1;
        }
    }
    if (!changed) {
        close(fd);
        return YES;
    }
    // Same inode, header region only: pwrite the whole
    // buffer would also work but needlessly rewrites MBs.
    // Slices sit at page offsets; write each slice header
    // span (commands end + inserted bytes <= pad we
    // verified, bounded by kMaxLoadCommandBytes).
    for (NSUInteger i = 0; i < sliceCount; i++) {
        uint32_t sizeofcmds = 0;
        memcpy(&sizeofcmds, bytes + sliceOffsets[i] + 20, 4);
        NSUInteger span = kMachHeader64Size + sizeofcmds;
        NSUInteger written = 0;
        while (written < span) {
            ssize_t count = pwrite(fd, bytes + sliceOffsets[i] + written,
                                   span - written,
                                   (off_t)(sliceOffsets[i] + written));
            if (count < 0 && errno == EINTR) {
                continue;
            }
            if (count <= 0) {
                close(fd);
                return NO;
            }
            written += (NSUInteger)count;
        }
    }
    BOOL ok = fsync(fd) == 0;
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
                                              uint64_t *outCodeLimit) {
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
    if (version >= 0x20100) {
        if (length < 48) {
            return false;
        }
        // Scattered coverage hashes disjoint ranges instead of one prefix;
        // it is not verified here, so fail closed rather than guess.
        if (LCReadBE32(codeDirectory, 44) != 0) {
            return false;
        }
    }
    uint64_t codeLimit = codeLimit32;
    if (version >= 0x20300) {
        if (length < 64) {
            return false;
        }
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
    if ((uint64_t)hashOffset < specialBytes + 44 ||
        (uint64_t)hashOffset > (uint64_t)length ||
        codeBytes > (uint64_t)length - (uint64_t)hashOffset) {
        return false;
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
    if (ok) {
        uint32_t superLength = LCReadBE32(blob, 4);
        uint32_t count = LCReadBE32(blob, 8);
        ok = LCReadBE32(blob, 0) == kCSSuperBlobMagic &&
             superLength >= 12 && superLength <= signatureSize &&
             count > 0 && count <= kCSMaxSuperBlobEntries &&
             (uint64_t)12 + (uint64_t)count * 8 <= (uint64_t)superLength;
        for (uint32_t i = 0; ok && i < count; i++) {
            uint32_t type = LCReadBE32(blob, 12 + (size_t)i * 8);
            uint32_t offset = LCReadBE32(blob, 16 + (size_t)i * 8);
            bool isCodeDirectory = type == kCSSlotCodeDirectory ||
                (type >= kCSSlotAlternateCodeDirectories && type < kCSSlotSignature);
            if (!isCodeDirectory) {
                continue;
            }
            if (offset < 12 || offset >= superLength) {
                ok = false;
                break;
            }
            uint64_t entryCodeLimit = 0;
            ok = LCUpdaterVerifyCodeDirectoryPages(fd, sliceOffset, sliceSize,
                                                   signatureOffset,
                                                   blob + offset,
                                                   superLength - offset,
                                                   &entryCodeLimit);
            if (!ok) {
                break;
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

/// Every LC_SEGMENT_64 in the load-command prefix must describe
/// file bytes inside the slice, and at least one segment must
/// exist. A segment whose fileoff/filesize run past the slice is
/// a truncated or corrupt image dyld rejects at load, however
/// valid its header and signature blob look; the header-level
/// dylib check deliberately does not look this deep (it also
/// gates unsigned downloads), so the post-signing validator
/// checks it here. A zero-filesize segment (pure BSS-style
/// mapping) may point at the slice end but not past it. Section
/// records must also fit inside their segment command.
static BOOL LCUpdaterSliceSegmentsAreInBounds(const unsigned char *prefix,
                                              NSUInteger prefixLength,
                                              uint64_t sliceSize,
                                              BOOL swap) {
    uint32_t ncmds = 0;
    uint32_t sizeofcmds = 0;
    if (prefixLength < kMachHeader64Size ||
        !LCReadU32(prefix, prefixLength, 16, swap, &ncmds) ||
        !LCReadU32(prefix, prefixLength, 20, swap, &sizeofcmds) ||
        ncmds == 0 || ncmds > kMaxLoadCommands ||
        sizeofcmds < 8 || sizeofcmds > kMaxLoadCommandBytes ||
        (uint64_t)kMachHeader64Size + sizeofcmds > prefixLength) {
        return NO;
    }
    uint32_t cmdOffset = kMachHeader64Size;
    uint32_t commandsEnd = kMachHeader64Size + sizeofcmds;
    BOOL sawSegment = NO;
    for (uint32_t i = 0; i < ncmds; i++) {
        if (cmdOffset > commandsEnd || commandsEnd - cmdOffset < 8) {
            return NO;
        }
        uint32_t cmd = 0;
        uint32_t cmdsize = 0;
        if (!LCReadU32(prefix, prefixLength, cmdOffset, swap, &cmd) ||
            !LCReadU32(prefix, prefixLength, cmdOffset + 4, swap, &cmdsize) ||
            cmdsize < 8 || (cmdsize & 3u) != 0 || // host LC_RPATH 44/28, see LCLoadCommandsAreWellFormed
            cmdsize > commandsEnd - cmdOffset) {
            return NO;
        }
        if (cmd == kLCSegment64) {
            // segment_command_64: cmd, cmdsize, segname[16],
            // vmaddr, vmsize, fileoff, filesize, maxprot,
            // initprot, nsects, flags. Sections (80 bytes
            // each) follow the 72-byte command.
            uint32_t nsects = 0;
            uint64_t fileoff = 0;
            uint64_t filesize = 0;
            if (cmdsize < 72 ||
                !LCReadU64(prefix, prefixLength, cmdOffset + 40, swap,
                           &fileoff) ||
                !LCReadU64(prefix, prefixLength, cmdOffset + 48, swap,
                           &filesize) ||
                !LCReadU32(prefix, prefixLength, cmdOffset + 64, swap,
                           &nsects) ||
                (uint64_t)cmdsize < 72 + (uint64_t)nsects * 80 ||
                fileoff > sliceSize ||
                filesize > sliceSize - fileoff) {
                return NO;
            }
            sawSegment = YES;
        }
        cmdOffset += cmdsize;
    }
    return sawSegment && cmdOffset == commandsEnd;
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
    BOOL swap = NO;
    if (magic == kMHMagic64) {
        swap = NO;
    } else if (magic == kMHCigam64) {
        swap = YES;
    } else {
        return NO;
    }
    uint32_t cputype = 0;
    uint32_t filetype = 0;
    uint32_t ncmds = 0;
    uint32_t sizeofcmds = 0;
    if (!LCReadU32(header, sizeof(header), 4, swap, &cputype) ||
        !LCReadU32(header, sizeof(header), 12, swap, &filetype) ||
        !LCReadU32(header, sizeof(header), 16, swap, &ncmds) ||
        !LCReadU32(header, sizeof(header), 20, swap, &sizeofcmds) ||
        cputype != kCPUTypeARM64 ||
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
        ok = LCUpdaterSliceSegmentsAreInBounds(prefix, prefixLength,
                                               sliceSize, swap) &&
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
            if (magic == kMHMagic64 || magic == kMHCigam64) {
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
