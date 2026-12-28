// LCAppUpdater — macOS tests for strict Mach-O dylib validation.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterMachO.h"
#import <CommonCrypto/CommonDigest.h>
#import <errno.h>
#import <fcntl.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

static const uint32_t kMHMagic64 = 0xfeedfacf;
static const uint32_t kFatMagic = 0xcafebabe;
static const uint32_t kCPUTypeARM64 = 0x0100000c;
static const uint32_t kCPUTypeX8664 = 0x01000007;
static const uint32_t kMHDylib = 6;
static const uint32_t kMHExecutable = 2;
static const uint32_t kLCCodeSignature = 0x1d;

static void LCWriteU32(NSMutableData *data, NSUInteger offset, uint32_t value) {
    [data replaceBytesInRange:NSMakeRange(offset, 4) withBytes:&value length:4];
}

static void LCWriteU32BE(NSMutableData *data, NSUInteger offset, uint32_t value) {
    unsigned char bytes[4] = {
        (unsigned char)((value >> 24) & 0xff),
        (unsigned char)((value >> 16) & 0xff),
        (unsigned char)((value >> 8) & 0xff),
        (unsigned char)(value & 0xff)
    };
    [data replaceBytesInRange:NSMakeRange(offset, 4) withBytes:bytes length:4];
}

static NSMutableData *LCThinMachO(uint32_t cputype, uint32_t filetype) {
    NSMutableData *data = [NSMutableData dataWithLength:512];
    LCWriteU32(data, 0, kMHMagic64);
    LCWriteU32(data, 4, cputype);
    LCWriteU32(data, 12, filetype);
    // One LC_SEGMENT_64 load command (72 bytes).
    LCWriteU32(data, 16, 1);
    LCWriteU32(data, 20, 72);
    LCWriteU32(data, 32, 0x19);
    LCWriteU32(data, 36, 72);
    return data;
}

static NSMutableData *LCFatMachO(uint32_t cputype, uint32_t filetype, BOOL breakBounds) {
    NSUInteger sliceOffset = 4096;
    NSUInteger sliceSize = 512;
    NSUInteger total = sliceOffset + sliceSize + (breakBounds ? 0 : 0);
    NSMutableData *data = [NSMutableData dataWithLength:total];
    LCWriteU32BE(data, 0, kFatMagic);
    LCWriteU32BE(data, 4, 1);
    LCWriteU32BE(data, 8, cputype);
    LCWriteU32BE(data, 12, 0);
    LCWriteU32BE(data, 16, breakBounds ? (uint32_t)(total + 4096) : (uint32_t)sliceOffset);
    LCWriteU32BE(data, 20, (uint32_t)sliceSize);
    NSMutableData *slice = LCThinMachO(cputype, filetype);
    [data replaceBytesInRange:NSMakeRange(sliceOffset, slice.length) withBytes:slice.bytes length:slice.length];
    return data;
}

/// Fat file with `archCount` entries: entry 0 is a valid arm64
/// dylib slice, the rest are x86_64 entries pointing at the
/// same slice bytes (skipped by the sniffer).
static NSMutableData *LCFatMachOWithArchCount(uint32_t archCount) {
    NSUInteger headerSize = 8 + (NSUInteger)archCount * 20;
    NSUInteger firstSlice = (headerSize + 4095) / 4096 * 4096;
    NSUInteger sliceSize = 512;
    NSUInteger total = firstSlice + (NSUInteger)archCount * 4096;
    NSMutableData *data = [NSMutableData dataWithLength:total];
    LCWriteU32BE(data, 0, kFatMagic);
    LCWriteU32BE(data, 4, archCount);
    for (uint32_t i = 0; i < archCount; i++) {
        NSUInteger base = 8 + (NSUInteger)i * 20;
        NSUInteger sliceOffset = firstSlice + (NSUInteger)i * 4096;
        LCWriteU32BE(data, base, i == 0 ? kCPUTypeARM64 : kCPUTypeX8664);
        LCWriteU32BE(data, base + 4, 0);
        LCWriteU32BE(data, base + 8, (uint32_t)sliceOffset);
        LCWriteU32BE(data, base + 12, (uint32_t)sliceSize);
        LCWriteU32BE(data, base + 16, 12);
        NSMutableData *slice = LCThinMachO(
            i == 0 ? kCPUTypeARM64 : kCPUTypeX8664, kMHDylib);
        [data replaceBytesInRange:NSMakeRange(sliceOffset, slice.length)
                        withBytes:slice.bytes length:slice.length];
    }
    return data;
}

static NSMutableData *LCSignedMachO(uint32_t cputype,
                                    uint32_t filetype,
                                    uint32_t signatureOffset,
                                    uint32_t signatureSize,
                                    BOOL includeCommand) {
    NSMutableData *data = [NSMutableData dataWithLength:1024];
    LCWriteU32(data, 0, kMHMagic64);
    LCWriteU32(data, 4, cputype);
    LCWriteU32(data, 12, filetype);
    LCWriteU32(data, 16, includeCommand ? 1 : 0);
    LCWriteU32(data, 20, includeCommand ? 16 : 0);
    if (includeCommand) {
        LCWriteU32(data, 32, kLCCodeSignature);
        LCWriteU32(data, 36, 16);
        LCWriteU32(data, 40, signatureOffset);
        LCWriteU32(data, 44, signatureSize);
    }
    return data;
}

static NSMutableData *LCSignedFatMachO(uint32_t cputype, uint32_t filetype) {
    NSUInteger sliceOffset = 4096;
    NSUInteger sliceSize = 1024;
    NSMutableData *data = [NSMutableData dataWithLength:sliceOffset + sliceSize];
    LCWriteU32BE(data, 0, kFatMagic);
    LCWriteU32BE(data, 4, 1);
    LCWriteU32BE(data, 8, cputype);
    LCWriteU32BE(data, 12, 0);
    LCWriteU32BE(data, 16, (uint32_t)sliceOffset);
    LCWriteU32BE(data, 20, (uint32_t)sliceSize);
    NSMutableData *slice = LCSignedMachO(cputype, filetype, 256, 64, YES);
    [data replaceBytesInRange:NSMakeRange(sliceOffset, slice.length)
                      withBytes:slice.bytes
                        length:slice.length];
    return data;
}

static void LCWriteU64(NSMutableData *data, NSUInteger offset, uint64_t value) {
    [data replaceBytesInRange:NSMakeRange(offset, 8) withBytes:&value length:8];
}

/// Synthetic signed arm64 Mach-O: one LC_SEGMENT_64 covering the
/// first page, an LC_CODE_SIGNATURE at offset 4096 whose
/// SuperBlob holds one SHA-256 CodeDirectory (page size 4096,
/// codeLimit 4096, one code slot hashing the first page). The
/// segment filesize is a parameter so the out-of-bounds variant
/// still carries a correct page hash — rejection must then come
/// from the segment check, not the hash. Tampering flips a
/// covered byte after hashing.
static NSMutableData *LCSignedDylibFixture(uint32_t filetype,
                                           uint64_t segmentFilesize,
                                           BOOL includeSignature,
                                           BOOL tamper) {
    const uint32_t signatureOffset = 4096;
    const uint32_t signatureSize = 96; // SuperBlob 20 + CodeDirectory 76
    NSMutableData *data = [NSMutableData dataWithLength:
        includeSignature ? signatureOffset + signatureSize
                         : signatureOffset];
    LCWriteU32(data, 0, kMHMagic64);
    LCWriteU32(data, 4, kCPUTypeARM64);
    LCWriteU32(data, 12, filetype);
    LCWriteU32(data, 16, includeSignature ? 2 : 1);
    LCWriteU32(data, 20, includeSignature ? 88 : 72);
    // LC_SEGMENT_64 at 32.
    LCWriteU32(data, 32, 0x19);
    LCWriteU32(data, 36, 72);
    LCWriteU64(data, 64, 4096);              // vmsize
    LCWriteU64(data, 72, 0);                 // fileoff
    LCWriteU64(data, 80, segmentFilesize);   // filesize
    if (!includeSignature) {
        return data;
    }
    // LC_CODE_SIGNATURE at 104.
    LCWriteU32(data, 104, kLCCodeSignature);
    LCWriteU32(data, 108, 16);
    LCWriteU32(data, 112, signatureOffset);
    LCWriteU32(data, 116, signatureSize);
    // SuperBlob header + one index entry (type 0, offset 20).
    LCWriteU32BE(data, signatureOffset, 0xfade0cc0);
    LCWriteU32BE(data, signatureOffset + 4, signatureSize);
    LCWriteU32BE(data, signatureOffset + 8, 1);
    LCWriteU32BE(data, signatureOffset + 12, 0);
    LCWriteU32BE(data, signatureOffset + 16, 20);
    // CodeDirectory at signatureOffset + 20.
    NSUInteger cd = signatureOffset + 20;
    LCWriteU32BE(data, cd, 0xfade0c02);
    LCWriteU32BE(data, cd + 4, 76);
    LCWriteU32BE(data, cd + 8, 0x20000);
    LCWriteU32BE(data, cd + 16, 44);   // hashOffset
    LCWriteU32BE(data, cd + 28, 1);    // nCodeSlots
    LCWriteU32BE(data, cd + 32, signatureOffset); // codeLimit
    unsigned char hashFields[4] = {32, 2, 0, 12}; // hashSize/type/platform/pageLog2
    [data replaceBytesInRange:NSMakeRange(cd + 36, 4)
                    withBytes:hashFields length:4];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, signatureOffset, digest);
    [data replaceBytesInRange:NSMakeRange(cd + 44, sizeof(digest))
                    withBytes:digest length:sizeof(digest)];
    if (tamper) {
        unsigned char *bytes = data.mutableBytes;
        bytes[2048] ^= 0xff;
    }
    return data;
}

/// Synthetic slice for signed-vs-staged binding tests:
/// __TEXT (one section) + __LINKEDIT + optional LC_UUID +
/// both exact LC_RPATHs (+ LC_CODE_SIGNATURE when signed)
/// in header pad, pattern data at 512..1024, signature
/// blob at 1024 when signed. `count2Blob` makes the
/// SuperBlob carry a primary CodeDirectory whose length
/// (4160) sits in the alternate-CD type range plus a
/// Requirements entry — the shape real signers emit and
/// a 12-byte-stride SuperBlob index walk misreads.
/// `sectionAtCommandsEnd` puts zero-filled section data
/// exactly at the unsigned commandsEnd, where an added
/// signature command would land.
static NSMutableData *LCBindingSlice(uint32_t cputype,
                                     uint32_t cpusubtype,
                                     unsigned char uuidByte,
                                     BOOL includeUUID,
                                     BOOL signedSlice,
                                     BOOL count2Blob,
                                     BOOL sectionAtCommandsEnd) {
    const NSUInteger blobSize = count2Blob ? 4204 : 96;
    NSUInteger size = signedSlice ? 1024 + blobSize : 1024;
    NSMutableData *data = [NSMutableData dataWithLength:size];
    unsigned char *bytes = data.mutableBytes;
    uint32_t sizeofcmds = 152 + 72 + (includeUUID ? 24 : 0) +
        48 + 32 + (signedSlice ? 16 : 0);
    uint32_t ncmds = 4 + (includeUUID ? 1 : 0) +
        (signedSlice ? 1 : 0);
    uint32_t unsignedCommandsEnd = 32 + 152 + 72 +
        (includeUUID ? 24 : 0) + 48 + 32;
    LCWriteU32(data, 0, kMHMagic64);
    LCWriteU32(data, 4, cputype);
    LCWriteU32(data, 8, cpusubtype);
    LCWriteU32(data, 12, kMHDylib);
    LCWriteU32(data, 16, ncmds);
    LCWriteU32(data, 20, sizeofcmds);
    NSUInteger off = 32;
    // __TEXT with one section.
    LCWriteU32(data, off, 0x19);
    LCWriteU32(data, off + 4, 152);
    memcpy(bytes + off + 8, "__TEXT", 6);
    LCWriteU64(data, off + 32, 8192); // vmsize
    LCWriteU64(data, off + 48, 512);  // filesize
    LCWriteU32(data, off + 56, 7);
    LCWriteU32(data, off + 60, 5);
    LCWriteU32(data, off + 64, 1); // nsects
    NSUInteger sec = off + 72;
    if (sectionAtCommandsEnd) {
        memcpy(bytes + sec, "__data", 6);
        memcpy(bytes + sec + 16, "__TEXT", 6);
        LCWriteU64(data, sec + 32, unsignedCommandsEnd);
        LCWriteU64(data, sec + 40, 48);
        LCWriteU32(data, sec + 48, unsignedCommandsEnd);
    } else {
        memcpy(bytes + sec, "__bss", 5);
        memcpy(bytes + sec + 16, "__DATA", 6);
        LCWriteU64(data, sec + 32, 512);  // addr
        LCWriteU64(data, sec + 40, 5000); // size
        LCWriteU32(data, sec + 48, 2000); // offset
        LCWriteU32(data, sec + 64, 0x1);  // S_ZEROFILL
    }
    off += 152;
    // __LINKEDIT covering the blob when signed.
    uint64_t linkeditSize = signedSlice ? 512 + blobSize : 512;
    LCWriteU32(data, off, 0x19);
    LCWriteU32(data, off + 4, 72);
    memcpy(bytes + off + 8, "__LINKEDIT", 10);
    LCWriteU64(data, off + 24, 8192); // vmaddr
    LCWriteU64(data, off + 32, linkeditSize);
    LCWriteU64(data, off + 40, 512); // fileoff
    LCWriteU64(data, off + 48, linkeditSize);
    LCWriteU32(data, off + 56, 7);
    LCWriteU32(data, off + 60, 1);
    off += 72;
    if (includeUUID) {
        LCWriteU32(data, off, 0x1b);
        LCWriteU32(data, off + 4, 24);
        memset(bytes + off + 8, uuidByte, 16);
        off += 24;
    }
    const char *execRPath = "@executable_path/../../Tweaks";
    LCWriteU32(data, off, 0x8000001c);
    LCWriteU32(data, off + 4, 48);
    LCWriteU32(data, off + 8, 12);
    memcpy(bytes + off + 12, execRPath, strlen(execRPath) + 1);
    off += 48;
    LCWriteU32(data, off, 0x8000001c);
    LCWriteU32(data, off + 4, 32);
    LCWriteU32(data, off + 8, 12);
    memcpy(bytes + off + 12, "@loader_path", 13);
    off += 32;
    if (signedSlice) {
        LCWriteU32(data, off, kLCCodeSignature);
        LCWriteU32(data, off + 4, 16);
        LCWriteU32(data, off + 8, 1024);
        LCWriteU32(data, off + 12, (uint32_t)blobSize);
        off += 16;
    }
    for (NSUInteger i = 512; i < 1024; i++) {
        bytes[i] = (unsigned char)(i % 251);
    }
    if (signedSlice) {
        NSUInteger blob = 1024;
        uint32_t cdOffset = count2Blob ? 28 : 20;
        LCWriteU32BE(data, blob, 0xfade0cc0);
        LCWriteU32BE(data, blob + 4, (uint32_t)blobSize);
        LCWriteU32BE(data, blob + 8, count2Blob ? 2 : 1);
        LCWriteU32BE(data, blob + 12, 0); // primary CD
        LCWriteU32BE(data, blob + 16, cdOffset);
        if (count2Blob) {
            LCWriteU32BE(data, blob + 20, 2); // requirements
            LCWriteU32BE(data, blob + 24, cdOffset + 4160);
            LCWriteU32BE(data, blob + cdOffset + 4160,
                         0xfade0c01);
            LCWriteU32BE(data, blob + cdOffset + 4164, 16);
        }
        NSUInteger cd = blob + cdOffset;
        LCWriteU32BE(data, cd, 0xfade0c02);
        LCWriteU32BE(data, cd + 4, count2Blob ? 4160 : 76);
        LCWriteU32BE(data, cd + 8, 0x20000);
        LCWriteU32BE(data, cd + 16, 44); // hashOffset
        LCWriteU32BE(data, cd + 28, 1);  // nCodeSlots
        LCWriteU32BE(data, cd + 32, 1024); // codeLimit
        unsigned char hashFields[4] = {32, 2, 0, 12};
        [data replaceBytesInRange:NSMakeRange(cd + 36, 4)
                        withBytes:hashFields length:4];
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(data.bytes, 1024, digest);
        [data replaceBytesInRange:NSMakeRange(cd + 44,
                                              sizeof(digest))
                        withBytes:digest length:sizeof(digest)];
    }
    return data;
}

/// Fat file: arm64 slice at 4096, second slice at 16384,
/// zero gaps, table subtypes mirrored from slice headers.
static NSMutableData *LCBindingFat(NSData *arm64Slice,
                                   NSData *otherSlice) {
    NSMutableData *data =
        [NSMutableData dataWithLength:16384 + otherSlice.length];
    uint32_t subtypeA = 0, subtypeB = 0, typeB = 0;
    memcpy(&subtypeA, (const unsigned char *)arm64Slice.bytes + 8, 4);
    memcpy(&typeB, (const unsigned char *)otherSlice.bytes + 4, 4);
    memcpy(&subtypeB, (const unsigned char *)otherSlice.bytes + 8, 4);
    LCWriteU32BE(data, 0, kFatMagic);
    LCWriteU32BE(data, 4, 2);
    LCWriteU32BE(data, 8, kCPUTypeARM64);
    LCWriteU32BE(data, 12, subtypeA);
    LCWriteU32BE(data, 16, 4096);
    LCWriteU32BE(data, 20, (uint32_t)arm64Slice.length);
    LCWriteU32BE(data, 24, 12);
    LCWriteU32BE(data, 28, typeB);
    LCWriteU32BE(data, 32, subtypeB);
    LCWriteU32BE(data, 36, 16384);
    LCWriteU32BE(data, 40, (uint32_t)otherSlice.length);
    LCWriteU32BE(data, 44, 12);
    [data replaceBytesInRange:NSMakeRange(4096, arm64Slice.length)
                    withBytes:arm64Slice.bytes
                       length:arm64Slice.length];
    [data replaceBytesInRange:NSMakeRange(16384, otherSlice.length)
                    withBytes:otherSlice.bytes
                       length:otherSlice.length];
    return data;
}

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCExpect(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

// The signed-executable helpers below are only used by the
// __arm64__ host checks in main; on x86_64 hosts (Intel CI
// runners) they would be unused-function errors under -Werror.
#if defined(__arm64__)


static NSString *LCActiveSignedDylibFixturePath(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *developerDirs = [NSMutableArray array];
    NSString *environmentDeveloperDir = [NSProcessInfo processInfo].environment[@"DEVELOPER_DIR"];
    if (environmentDeveloperDir.length) {
        [developerDirs addObject:environmentDeveloperDir];
    }
    NSString *selectedLink = [fm destinationOfSymbolicLinkAtPath:@"/var/db/xcode_select_link"
                                                            error:nil];
    if (selectedLink.length) {
        [developerDirs addObject:selectedLink.stringByStandardizingPath];
    }
    [developerDirs addObject:@"/Applications/Xcode.app/Contents/Developer"];
    for (NSString *developerDir in developerDirs) {
        NSString *dylibPath = [developerDir stringByAppendingPathComponent:@"usr/lib/libxcrun.dylib"];
        if ([fm fileExistsAtPath:dylibPath]) {
            return dylibPath;
        }
    }
    return nil;
}

// Diagnostic probe for the signed-executable acceptance tests. The shipped
// validator returns a bare BOOL, so a CI failure used to say nothing about
// which layer rejected (page hashes, kernel attachment, the coverage
// write-back check, or Library Validation). This prints, per arm64 slice,
// every CodeDirectory's hashType/hashSize/pageSize/nCodeSlots/codeLimit and
// the kernel's actual F_ADDFILESIGS_RETURN write-back value next to
// codeLimit and sliceOffset, plus the F_CHECK_LV result. It never affects
// pass/fail. Printed unconditionally for /bin/ls and the test binary so a
// green log also records the write-back semantics; printed on failure for
// the copy-based tests.
static uint32_t LCProbeBE32(const unsigned char *bytes, NSUInteger length, NSUInteger offset) {
    if (!bytes || offset > length || length - offset < 4) {
        return 0;
    }
    return ((uint32_t)bytes[offset] << 24) |
           ((uint32_t)bytes[offset + 1] << 16) |
           ((uint32_t)bytes[offset + 2] << 8) |
           (uint32_t)bytes[offset + 3];
}

static void LCDiagnoseSignedExecutable(NSString *path, NSString *label) {
    fprintf(stderr, "DIAG %s: %s\n", label.UTF8String, path.UTF8String);
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) {
        fprintf(stderr, "DIAG %s: unreadable or empty file\n", label.UTF8String);
        return;
    }
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    LCUpdaterMachOCodeSignature signatures[4];
    memset(signatures, 0, sizeof(signatures));
    NSUInteger count = LCUpdaterFindArm64CodeSignatures(data, signatures, 4);
    fprintf(stderr, "DIAG %s: fileSize=%llu arm64Signatures=%llu\n",
            label.UTF8String, (unsigned long long)data.length,
            (unsigned long long)count);
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    for (NSUInteger s = 0; s < count; s++) {
        uint64_t sliceOffset = signatures[s].sliceOffset;
        uint32_t signatureOffset = signatures[s].signatureOffset;
        uint32_t signatureSize = signatures[s].signatureSize;
        fprintf(stderr,
                "DIAG %s: slice[%llu] sliceOffset=%llu signatureOffset=%u signatureSize=%u\n",
                label.UTF8String, (unsigned long long)s,
                (unsigned long long)sliceOffset, signatureOffset, signatureSize);
        NSUInteger superBlob = (NSUInteger)(sliceOffset + signatureOffset);
        uint32_t superLength = LCProbeBE32(bytes, data.length, superBlob + 4);
        uint32_t entryCount = LCProbeBE32(bytes, data.length, superBlob + 8);
        fprintf(stderr, "DIAG %s: superBlob magic=%#x length=%u entries=%u\n",
                label.UTF8String,
                LCProbeBE32(bytes, data.length, superBlob), superLength, entryCount);
        if (entryCount > 64) {
            entryCount = 64;
        }
        for (uint32_t i = 0; i < entryCount; i++) {
            uint32_t type = LCProbeBE32(bytes, data.length, superBlob + 12 + (NSUInteger)i * 8);
            uint32_t offset = LCProbeBE32(bytes, data.length, superBlob + 16 + (NSUInteger)i * 8);
            BOOL isCodeDirectory = type == 0 || (type >= 0x1000 && type < 0x10000);
            if (!isCodeDirectory) {
                fprintf(stderr, "DIAG %s: entry[%u] type=%#x offset=%u (not a CodeDirectory)\n",
                        label.UTF8String, i, type, offset);
                continue;
            }
            NSUInteger cd = superBlob + offset;
            uint32_t version = LCProbeBE32(bytes, data.length, cd + 8);
            uint32_t codeLimit32 = LCProbeBE32(bytes, data.length, cd + 32);
            uint64_t codeLimit64 = 0;
            if (version >= 0x20300) {
                codeLimit64 = ((uint64_t)LCProbeBE32(bytes, data.length, cd + 56) << 32) |
                              (uint64_t)LCProbeBE32(bytes, data.length, cd + 60);
            }
            unsigned hashSize = cd + 39 < data.length ? bytes[cd + 36] : 0;
            unsigned hashType = cd + 39 < data.length ? bytes[cd + 37] : 0;
            unsigned pageLog2 = cd + 39 < data.length ? bytes[cd + 39] : 0;
            fprintf(stderr,
                    "DIAG %s: CD type=%#x version=%#x hashType=%u hashSize=%u pageLog2=%u "
                    "nSpecialSlots=%u nCodeSlots=%u codeLimit=%u codeLimit64=%llu hashOffset=%u\n",
                    label.UTF8String, type, version, hashType, hashSize, pageLog2,
                    LCProbeBE32(bytes, data.length, cd + 24),
                    LCProbeBE32(bytes, data.length, cd + 28),
                    codeLimit32, (unsigned long long)codeLimit64,
                    LCProbeBE32(bytes, data.length, cd + 16));
        }
        if (fd < 0) {
            fprintf(stderr, "DIAG %s: open failed errno=%d (%s)\n",
                    label.UTF8String, errno, strerror(errno));
            continue;
        }
        fsignatures_t kernelSignatures;
        memset(&kernelSignatures, 0, sizeof(kernelSignatures));
        kernelSignatures.fs_file_start = (off_t)sliceOffset;
        kernelSignatures.fs_blob_start = (void *)(uintptr_t)signatureOffset;
        kernelSignatures.fs_blob_size = (size_t)signatureSize;
        errno = 0;
        int attachResult = fcntl(fd, F_ADDFILESIGS_RETURN, &kernelSignatures);
        int attachErrno = errno;
        fprintf(stderr,
                "DIAG %s: F_ADDFILESIGS_RETURN result=%d errno=%d (%s) writeBack=%lld\n",
                label.UTF8String, attachResult, attachErrno, strerror(attachErrno),
                (long long)kernelSignatures.fs_file_start);
        char messageBuffer[512];
        memset(messageBuffer, 0, sizeof(messageBuffer));
        fchecklv_t checkInfo;
        memset(&checkInfo, 0, sizeof(checkInfo));
        checkInfo.lv_file_start = (off_t)sliceOffset;
        checkInfo.lv_error_message_size = sizeof(messageBuffer);
        checkInfo.lv_error_message = messageBuffer;
        errno = 0;
        int lvResult = fcntl(fd, F_CHECK_LV, &checkInfo);
        int lvErrno = errno;
        fprintf(stderr, "DIAG %s: F_CHECK_LV result=%d errno=%d (%s) message=%s\n",
                label.UTF8String, lvResult, lvErrno, strerror(lvErrno), messageBuffer);
    }
    if (fd >= 0) {
        close(fd);
    }
}

// Kernel attachment alone does not validate code page hashes (the kernel
// checks them lazily on page fault), so a signed executable with one flipped
// code byte used to be judged valid and could confirm a keep-count-0
// auto-deletion of the only archived IPA. Writes an untouched copy and a
// copy with one covered code byte flipped; only the untouched copy may
// validate.
static BOOL LCTamperedCopyIsRejected(NSString *sourcePath,
                                     NSString *tamperedPath,
                                     NSString *untouchedPath) {
    NSData *original = [NSData dataWithContentsOfFile:sourcePath];
    if (!original.length) {
        return NO;
    }
    LCUpdaterMachOCodeSignature signatures[4];
    NSUInteger count = LCUpdaterFindArm64CodeSignatures(original, signatures, 4);
    if (count == 0) {
        return NO;
    }
    // Halfway to the signature blob: past the header and load commands, well
    // inside the CodeDirectory-covered code region, so rejection must come
    // from page-hash verification rather than parsing.
    uint64_t flipOffset = signatures[0].sliceOffset + signatures[0].signatureOffset / 2;
    if (signatures[0].signatureOffset < 8192 || flipOffset >= original.length) {
        return NO;
    }
    NSMutableData *tampered = [original mutableCopy];
    unsigned char *bytes = tampered.mutableBytes;
    bytes[flipOffset] ^= 0xff;
    if (![tampered writeToFile:tamperedPath atomically:YES] ||
        ![original writeToFile:untouchedPath atomically:YES]) {
        return NO;
    }
    BOOL tamperedValid = LCUpdaterFileHasValidCodeSignature(tamperedPath);
    BOOL untouchedValid = LCUpdaterFileHasValidCodeSignature(untouchedPath);
    if (tamperedValid) {
        fprintf(stderr, "DIAG tamper: tampered copy was ACCEPTED (flipOffset=%llu)\n",
                (unsigned long long)flipOffset);
        LCDiagnoseSignedExecutable(tamperedPath, @"tampered-accepted");
    }
    if (!untouchedValid) {
        fprintf(stderr, "DIAG tamper: untouched copy was REJECTED\n");
        LCDiagnoseSignedExecutable(untouchedPath, @"untouched-rejected");
    }
    return !tamperedValid && untouchedValid;
}
#endif // __arm64__

int main(void) {
    int failures = 0;

    if (!LCUpdaterDataIsMachODylib(LCThinMachO(kCPUTypeARM64, kMHDylib))) {
        failures += LCFail(@"thin arm64 dylib");
    } else {
        failures += LCPass(@"thin arm64 dylib");
    }
    if (LCUpdaterDataIsMachODylib(LCThinMachO(kCPUTypeX8664, kMHDylib))) {
        failures += LCFail(@"thin x86_64 rejected");
    } else {
        failures += LCPass(@"thin x86_64 rejected");
    }
    if (LCUpdaterDataIsMachODylib(LCThinMachO(kCPUTypeARM64, kMHExecutable))) {
        failures += LCFail(@"arm64 executable rejected");
    } else {
        failures += LCPass(@"arm64 executable rejected");
    }
    NSMutableData *html = [NSMutableData dataWithLength:512];
    NSData *htmlText = [@"<!doctype html><html></html>" dataUsingEncoding:NSUTF8StringEncoding];
    [html replaceBytesInRange:NSMakeRange(0, htmlText.length) withBytes:htmlText.bytes length:htmlText.length];
    if (LCUpdaterDataIsMachODylib(html)) {
        failures += LCFail(@"html rejected");
    } else {
        failures += LCPass(@"html rejected");
    }
    if (!LCUpdaterDataIsMachODylib(LCFatMachO(kCPUTypeARM64, kMHDylib, NO))) {
        failures += LCFail(@"fat arm64 dylib");
    } else {
        failures += LCPass(@"fat arm64 dylib");
    }
    if (LCUpdaterDataIsMachODylib(LCFatMachO(kCPUTypeX8664, kMHDylib, NO))) {
        failures += LCFail(@"fat x86_64 rejected");
    } else {
        failures += LCPass(@"fat x86_64 rejected");
    }
    if (LCUpdaterDataIsMachODylib(LCFatMachO(kCPUTypeARM64, kMHDylib, YES))) {
        failures += LCFail(@"out-of-bounds fat slice rejected");
    } else {
        failures += LCPass(@"out-of-bounds fat slice rejected");
    }
    if (LCUpdaterDataIsMachODylib(LCFatMachO(kCPUTypeARM64, kMHExecutable, NO))) {
        failures += LCFail(@"fat arm64 executable rejected");
    } else {
        failures += LCPass(@"fat arm64 executable rejected");
    }
    if (!LCUpdaterDataIsMachODylib(LCFatMachOWithArchCount(17))) {
        failures += LCFail(@"fat 17 archs accepted (unified 64 cap)");
    } else {
        failures += LCPass(@"fat 17 archs accepted (unified 64 cap)");
    }
    if (LCUpdaterDataIsMachODylib(LCFatMachOWithArchCount(65))) {
        failures += LCFail(@"fat 65 archs rejected");
    } else {
        failures += LCPass(@"fat 65 archs rejected");
    }
    {
        // rpath patch regression (device 2026-12-27):
        // LiveContainer LCPatchAddRPath writes LC_RPATH
        // cmdsize 44/28 (4-aligned); validator must accept
        // that shape, and our own patch writes 48/32.
        NSMutableData *hostPatched = LCThinMachO(kCPUTypeARM64, kMHDylib);
        LCWriteU32(hostPatched, 16, 3);
        LCWriteU32(hostPatched, 20, 72 + 44 + 28);
        LCWriteU32(hostPatched, 32 + 72, 0x8000001c);
        LCWriteU32(hostPatched, 32 + 72 + 4, 44);
        LCWriteU32(hostPatched, 32 + 72 + 8, 12);
        memcpy((unsigned char *)hostPatched.mutableBytes + 32 + 72 + 12,
               "@executable_path/../../Tweaks", 30);
        LCWriteU32(hostPatched, 32 + 72 + 44, 0x8000001c);
        LCWriteU32(hostPatched, 32 + 72 + 44 + 4, 28);
        LCWriteU32(hostPatched, 32 + 72 + 44 + 8, 12);
        memcpy((unsigned char *)hostPatched.mutableBytes + 32 + 72 + 44 + 12,
               "@loader_path", 13);
        failures += LCExpect(LCUpdaterDataIsMachODylib(hostPatched),
                             @"host 44/28 LC_RPATH chain accepted");
        // Truncated: segment file range past EOF rejected
        // even with a well-formed command chain.
        NSMutableData *truncated = LCThinMachO(kCPUTypeARM64, kMHDylib);
        LCWriteU32(truncated, 32 + 48, 4096); // filesize lo
        failures += LCExpect(!LCUpdaterDataIsMachODylib(truncated),
                             @"segment past EOF (truncated) rejected");
        // Own patch: file round-trip, idempotent, validator
        // passes afterwards.
        NSString *patchPath = [NSTemporaryDirectory()
            stringByAppendingPathComponent:
                [NSString stringWithFormat:@"lc-rpath-%@.dylib",
                                           NSUUID.UUID.UUIDString]];
        NSMutableData *thin = LCThinMachO(kCPUTypeARM64, kMHDylib);
        BOOL wrote = [thin writeToFile:patchPath atomically:NO];
        BOOL patched = wrote && LCUpdaterPatchRPathsAtPath(patchPath);
        NSData *after = [NSData dataWithContentsOfFile:patchPath];
        uint32_t ncmdsAfter = 0, sizeofcmdsAfter = 0;
        if (after.length >= 32) {
            memcpy(&ncmdsAfter, (const unsigned char *)after.bytes + 16, 4);
            memcpy(&sizeofcmdsAfter, (const unsigned char *)after.bytes + 20, 4);
        }
        failures += LCExpect(patched && ncmdsAfter == 3 &&
                                 sizeofcmdsAfter == 72 + 48 + 32 &&
                                 LCUpdaterDataIsMachODylib(after),
                             @"own rpath patch 48/32 passes validator");
        BOOL repatched = LCUpdaterPatchRPathsAtPath(patchPath);
        NSData *afterTwice = [NSData dataWithContentsOfFile:patchPath];
        failures += LCExpect(repatched && [afterTwice isEqualToData:after],
                             @"rpath patch idempotent");
        // No zero header pad: refuse, file untouched.
        NSMutableData *noPad = LCThinMachO(kCPUTypeARM64, kMHDylib);
        ((unsigned char *)noPad.mutableBytes)[32 + 72] = 0xff;
        [noPad writeToFile:patchPath atomically:NO];
        failures += LCExpect(!LCUpdaterPatchRPathsAtPath(patchPath) &&
                                 [[NSData dataWithContentsOfFile:patchPath]
                                     isEqualToData:noPad],
                             @"rpath patch without header pad refused");
        [[NSFileManager defaultManager] removeItemAtPath:patchPath error:nil];
    }
    {
        // Header alone (no load commands) is not a dylib.
        NSMutableData *bare = LCThinMachO(kCPUTypeARM64, kMHDylib);
        LCWriteU32(bare, 16, 0);
        LCWriteU32(bare, 20, 0);
        if (LCUpdaterDataIsMachODylib(bare)) {
            failures += LCFail(@"thin header without load commands rejected");
        } else {
            failures += LCPass(@"thin header without load commands rejected");
        }
        // Unaligned / overrunning cmdsize chain rejected.
        NSMutableData *badChain = LCThinMachO(kCPUTypeARM64, kMHDylib);
        LCWriteU32(badChain, 36, 76);
        if (LCUpdaterDataIsMachODylib(badChain)) {
            failures += LCFail(@"cmdsize not ending at sizeofcmds rejected");
        } else {
            failures += LCPass(@"cmdsize not ending at sizeofcmds rejected");
        }
        // Overlapping fat slices rejected even with a valid
        // arm64 slice among them.
        NSMutableData *overlap = LCFatMachOWithArchCount(2);
        LCWriteU32BE(overlap, 8 + 20 + 8, 4096);
        if (LCUpdaterDataIsMachODylib(overlap)) {
            failures += LCFail(@"overlapping fat slices rejected");
        } else {
            failures += LCPass(@"overlapping fat slices rejected");
        }
        // fat64, both storages: BE (lipo) and LE (cigam64,
        // low word first).
        for (int le = 0; le < 2; le++) {
            NSMutableData *fat64 = [NSMutableData dataWithLength:4096 + 512];
            void (^write)(NSUInteger, uint32_t) = ^(NSUInteger off, uint32_t v) {
                if (le) { LCWriteU32(fat64, off, v); }
                else { LCWriteU32BE(fat64, off, v); }
            };
            write(0, 0xcafebabf);
            write(4, 1);
            write(8, kCPUTypeARM64);
            write(12, 0);
            // u64 word order follows storage: BE high
            // word first, LE low word first.
            write(16, le ? 4096 : 0); write(20, le ? 0 : 4096);
            write(24, le ? 512 : 0);  write(28, le ? 0 : 512);
            write(32, 12);                    // align
            write(36, 0);                     // reserved
            NSMutableData *slice = LCThinMachO(kCPUTypeARM64, kMHDylib);
            [fat64 replaceBytesInRange:NSMakeRange(4096, slice.length)
                             withBytes:slice.bytes length:slice.length];
            if (!LCUpdaterDataIsMachODylib(fat64)) {
                failures += LCFail(le ? @"fat64 LE dylib" : @"fat64 BE dylib");
            } else {
                failures += LCPass(le ? @"fat64 LE dylib" : @"fat64 BE dylib");
            }
        }
    }
    {
        NSMutableData *huge = LCThinMachO(kCPUTypeARM64, kMHDylib);
        [huge setLength:32 * 1024 * 1024 + 1];
        if (LCUpdaterDataIsMachODylib(huge)) {
            failures += LCFail(@"over 32MB dylib rejected");
        } else {
            failures += LCPass(@"over 32MB dylib rejected");
        }
    }

    LCUpdaterMachOCodeSignature signatures[2];
    memset(signatures, 0, sizeof(signatures));
    NSUInteger count = LCUpdaterFindArm64CodeSignatures(
        LCSignedMachO(kCPUTypeARM64, kMHExecutable, 256, 64, YES), signatures, 2);
    if (count != 1 || signatures[0].sliceOffset != 0 ||
        signatures[0].signatureOffset != 256 || signatures[0].signatureSize != 64) {
        failures += LCFail(@"thin arm64 code signature located");
    } else {
        failures += LCPass(@"thin arm64 code signature located");
    }
    if (LCUpdaterFindArm64CodeSignatures(
            LCSignedMachO(kCPUTypeX8664, kMHExecutable, 256, 64, YES), signatures, 2) != 0) {
        failures += LCFail(@"non-arm64 code signature ignored");
    } else {
        failures += LCPass(@"non-arm64 code signature ignored");
    }
    if (LCUpdaterFindArm64CodeSignatures(
            LCSignedMachO(kCPUTypeARM64, kMHExecutable, 0, 0, NO), signatures, 2) != 0) {
        failures += LCFail(@"unsigned thin executable rejected");
    } else {
        failures += LCPass(@"unsigned thin executable rejected");
    }
    if (LCUpdaterFindArm64CodeSignatures(
            LCSignedMachO(kCPUTypeARM64, kMHExecutable, 1000, 64, YES), signatures, 2) != 0) {
        failures += LCFail(@"out-of-bounds code signature rejected");
    } else {
        failures += LCPass(@"out-of-bounds code signature rejected");
    }
    memset(signatures, 0, sizeof(signatures));
    count = LCUpdaterFindArm64CodeSignatures(
        LCSignedFatMachO(kCPUTypeARM64, kMHExecutable), signatures, 2);
    if (count != 1 || signatures[0].sliceOffset != 4096 ||
        signatures[0].signatureOffset != 256 || signatures[0].signatureSize != 64) {
        failures += LCFail(@"fat arm64 code signature located");
    } else {
        failures += LCPass(@"fat arm64 code signature located");
    }
    if (LCUpdaterFindArm64CodeSignatures(
            LCSignedFatMachO(kCPUTypeX8664, kMHExecutable), signatures, 2) != 0) {
        failures += LCFail(@"fat non-arm64 executable rejected");
    } else {
        failures += LCPass(@"fat non-arm64 executable rejected");
    }
    if (LCUpdaterFileHasValidCodeSignature(@"/path/that/does/not/exist")) {
        failures += LCFail(@"missing executable has no valid signature");
    } else {
        failures += LCPass(@"missing executable has no valid signature");
    }
    {
        // Section / linkedit / string offset validation
        // (route-A part3 M3): a crafted dylib whose segment
        // ranges are fine but whose section, chained-fixups,
        // dyld-info, encryption, note, or string ranges run
        // past the slice must not pass the download gate or
        // the post-sign gate.
        // Segment with one section pointing past EOF.
        NSMutableData *sectionPastEOF = [NSMutableData dataWithLength:512];
        LCWriteU32(sectionPastEOF, 0, kMHMagic64);
        LCWriteU32(sectionPastEOF, 4, kCPUTypeARM64);
        LCWriteU32(sectionPastEOF, 12, kMHDylib);
        LCWriteU32(sectionPastEOF, 16, 1);
        LCWriteU32(sectionPastEOF, 20, 72 + 80);
        LCWriteU32(sectionPastEOF, 32, 0x19);
        LCWriteU32(sectionPastEOF, 36, 72 + 80);
        LCWriteU64(sectionPastEOF, 64, 512);  // vmsize
        LCWriteU64(sectionPastEOF, 80, 512);  // filesize
        LCWriteU32(sectionPastEOF, 32 + 64, 1); // nsects
        LCWriteU64(sectionPastEOF, 32 + 72 + 40, 16); // section size
        LCWriteU32(sectionPastEOF, 32 + 72 + 48, 4096); // section offset
        failures += LCExpect(!LCUpdaterDataIsMachODylib(sectionPastEOF),
                             @"section past EOF rejected");
        // Zerofill section has no file bytes: same shape passes.
        LCWriteU32(sectionPastEOF, 32 + 72 + 64, 0x1); // S_ZEROFILL
        failures += LCExpect(LCUpdaterDataIsMachODylib(sectionPastEOF),
                             @"zerofill section past EOF accepted");
        // Section addressed outside its segment's vm range.
        LCWriteU64(sectionPastEOF, 32 + 72 + 32, 8192); // addr
        failures += LCExpect(!LCUpdaterDataIsMachODylib(sectionPastEOF),
                             @"section addr outside segment rejected");
        // One extra command after a valid segment.
        // (cmd, cmdsize, field offset, field value) cases
        // whose declared range runs past the 1024-byte slice.
        struct { uint32_t cmd; uint32_t cmdsize;
                 uint32_t field; uint32_t value;
                 __unsafe_unretained NSString *name; } rangeCases[] = {
            {0x80000034, 16, 8, 4096, @"chained fixups past EOF rejected"},
            {0x1e, 16, 8, 4096, @"segment split info past EOF rejected"},
            {0x80000033, 16, 8, 4096, @"exports trie past EOF rejected"},
            {0x36, 16, 8, 4096, @"atom info past EOF rejected"},
            {0x37, 16, 8, 4096, @"function variants past EOF rejected"},
            {0x38, 16, 8, 4096, @"function variant fixups past EOF rejected"},
            {0x2c, 24, 8, 4096, @"encryption range past EOF rejected"},
            {0x8000001c, 32, 8, 64, @"rpath string offset outside cmd rejected"},
            {0xc, 24, 8, 24, @"load dylib empty string rejected"},
        };
        for (NSUInteger i = 0;
             i < sizeof(rangeCases) / sizeof(rangeCases[0]); i++) {
            NSMutableData *data = [NSMutableData dataWithLength:1024];
            LCWriteU32(data, 0, kMHMagic64);
            LCWriteU32(data, 4, kCPUTypeARM64);
            LCWriteU32(data, 12, kMHDylib);
            LCWriteU32(data, 16, 2);
            LCWriteU32(data, 20, 72 + rangeCases[i].cmdsize);
            LCWriteU32(data, 32, 0x19);
            LCWriteU32(data, 36, 72);
            LCWriteU64(data, 64, 1024);
            LCWriteU64(data, 80, 1024);
            NSUInteger extra = 32 + 72;
            LCWriteU32(data, extra, rangeCases[i].cmd);
            LCWriteU32(data, extra + 4, rangeCases[i].cmdsize);
            LCWriteU32(data, extra + rangeCases[i].field,
                       rangeCases[i].value);
            if (rangeCases[i].cmd == 0x80000034 ||
                rangeCases[i].cmd == 0x1e ||
                rangeCases[i].cmd == 0x80000033 ||
                rangeCases[i].cmd == 0x36 ||
                rangeCases[i].cmd == 0x37 ||
                rangeCases[i].cmd == 0x38) {
                LCWriteU32(data, extra + 12, 64); // datasize
            }
            if (rangeCases[i].cmd == 0x2c) {
                LCWriteU32(data, extra + 12, 64); // cryptsize
            }
            failures += LCExpect(!LCUpdaterDataIsMachODylib(data),
                                 rangeCases[i].name);
        }
        // dyld-info bind pair past EOF; note past EOF;
        // unterminated rpath string.
        {
            NSMutableData *data = [NSMutableData dataWithLength:1024];
            LCWriteU32(data, 0, kMHMagic64);
            LCWriteU32(data, 4, kCPUTypeARM64);
            LCWriteU32(data, 12, kMHDylib);
            LCWriteU32(data, 16, 2);
            LCWriteU32(data, 20, 72 + 48);
            LCWriteU32(data, 32, 0x19);
            LCWriteU32(data, 36, 72);
            LCWriteU64(data, 64, 1024);
            LCWriteU64(data, 80, 1024);
            LCWriteU32(data, 104, 0x22); // LC_DYLD_INFO
            LCWriteU32(data, 108, 48);
            LCWriteU32(data, 104 + 16, 4096); // bind_off
            LCWriteU32(data, 104 + 20, 64);   // bind_size
            failures += LCExpect(!LCUpdaterDataIsMachODylib(data),
                                 @"dyld-info bind past EOF rejected");
            LCWriteU32(data, 104, 0x31); // LC_NOTE, cmdsize 48 >= 40
            LCWriteU64(data, 104 + 24, 4096);
            LCWriteU64(data, 104 + 32, 64);
            failures += LCExpect(!LCUpdaterDataIsMachODylib(data),
                                 @"note past EOF rejected");
        }
        {
            NSMutableData *data = LCThinMachO(kCPUTypeARM64, kMHDylib);
            LCWriteU32(data, 16, 2);
            LCWriteU32(data, 20, 72 + 32);
            LCWriteU32(data, 104, 0x8000001c);
            LCWriteU32(data, 108, 32);
            LCWriteU32(data, 112, 12);
            memset((unsigned char *)data.mutableBytes + 116, 'A', 20);
            failures += LCExpect(!LCUpdaterDataIsMachODylib(data),
                                 @"unterminated rpath string rejected");
        }
        // Subtype / endianness (m3).
        {
            NSMutableData *data = LCThinMachO(kCPUTypeARM64, kMHDylib);
            LCWriteU32(data, 8, 2); // arm64e
            failures += LCExpect(LCUpdaterDataIsMachODylib(data),
                                 @"thin arm64e dylib accepted");
            LCWriteU32(data, 8, 3); // unknown subtype
            failures += LCExpect(!LCUpdaterDataIsMachODylib(data),
                                 @"unknown arm64 subtype rejected");
            LCWriteU32(data, 8, 0);
            LCWriteU32(data, 0, 0xcffaedfe); // MH_CIGAM_64
            failures += LCExpect(!LCUpdaterDataIsMachODylib(data),
                                 @"big-endian arm64 header rejected");
        }
        // Fat: every arm64 slice judged, duplicates and
        // fat/slice subtype mismatch rejected.
        {
            // Two arm64 slices at 4096/8192, subtypes and
            // filetypes parameterized via the slices; fat
            // table subtypes mirror the slices unless the
            // caller overrides the second.
            NSMutableData *fat = [NSMutableData dataWithLength:8704];
            LCWriteU32BE(fat, 0, kFatMagic);
            LCWriteU32BE(fat, 4, 2);
            LCWriteU32BE(fat, 8, kCPUTypeARM64);
            LCWriteU32BE(fat, 12, 0);
            LCWriteU32BE(fat, 16, 4096);
            LCWriteU32BE(fat, 20, 512);
            LCWriteU32BE(fat, 24, 12);
            LCWriteU32BE(fat, 28, kCPUTypeARM64);
            LCWriteU32BE(fat, 32, 2);
            LCWriteU32BE(fat, 36, 8192);
            LCWriteU32BE(fat, 40, 512);
            LCWriteU32BE(fat, 44, 12);
            NSMutableData *sliceA = LCThinMachO(kCPUTypeARM64, kMHDylib);
            NSMutableData *sliceB = LCThinMachO(kCPUTypeARM64, kMHDylib);
            LCWriteU32(sliceB, 8, 2);
            [fat replaceBytesInRange:NSMakeRange(4096, 512)
                           withBytes:sliceA.bytes length:512];
            [fat replaceBytesInRange:NSMakeRange(8192, 512)
                           withBytes:sliceB.bytes length:512];
            failures += LCExpect(LCUpdaterDataIsMachODylib(fat),
                                 @"fat arm64+arm64e dylib accepted");
            NSMutableData *execSecond = [fat mutableCopy];
            LCWriteU32(execSecond, 8192 + 12, kMHExecutable);
            failures += LCExpect(!LCUpdaterDataIsMachODylib(execSecond),
                                 @"fat second arm64 executable rejected");
            NSMutableData *dup = [fat mutableCopy];
            LCWriteU32BE(dup, 32, 0);
            LCWriteU32(dup, 8192 + 8, 0);
            failures += LCExpect(!LCUpdaterDataIsMachODylib(dup),
                                 @"fat duplicate arm64 subtype rejected");
            NSMutableData *mismatch = [fat mutableCopy];
            LCWriteU32(mismatch, 8192 + 8, 0);
            failures += LCExpect(!LCUpdaterDataIsMachODylib(mismatch),
                                 @"fat/slice subtype mismatch rejected");
        }
        // Rpath insertion must not overwrite data starting
        // exactly at commandsEnd (M7), whatever command
        // declares it.
        {
            NSString *path = [NSTemporaryDirectory()
                stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"lc-rpath-m7-%@.dylib",
                                               NSUUID.UUID.UUIDString]];
            // Section data (zero-filled) at commandsEnd.
            NSMutableData *data = [NSMutableData dataWithLength:512];
            LCWriteU32(data, 0, kMHMagic64);
            LCWriteU32(data, 4, kCPUTypeARM64);
            LCWriteU32(data, 12, kMHDylib);
            LCWriteU32(data, 16, 1);
            LCWriteU32(data, 20, 72 + 80);
            LCWriteU32(data, 32, 0x19);
            LCWriteU32(data, 36, 72 + 80);
            LCWriteU64(data, 64, 512);
            LCWriteU64(data, 80, 512);
            LCWriteU32(data, 32 + 64, 1);
            LCWriteU64(data, 32 + 72 + 40, 48);
            LCWriteU32(data, 32 + 72 + 48, 32 + 72 + 80);
            [data writeToFile:path atomically:NO];
            failures += LCExpect(!LCUpdaterPatchRPathsAtPath(path) &&
                                     [[NSData dataWithContentsOfFile:path]
                                         isEqualToData:data],
                                 @"rpath patch over section at commandsEnd refused");
            // Linkedit-data (split info) at commandsEnd.
            NSMutableData *split = [NSMutableData dataWithLength:512];
            LCWriteU32(split, 0, kMHMagic64);
            LCWriteU32(split, 4, kCPUTypeARM64);
            LCWriteU32(split, 12, kMHDylib);
            LCWriteU32(split, 16, 2);
            LCWriteU32(split, 20, 72 + 16);
            LCWriteU32(split, 32, 0x19);
            LCWriteU32(split, 36, 72);
            LCWriteU64(split, 64, 512);
            LCWriteU64(split, 80, 512);
            LCWriteU32(split, 104, 0x1e); // LC_SEGMENT_SPLIT_INFO
            LCWriteU32(split, 108, 16);
            LCWriteU32(split, 112, 32 + 72 + 16);
            LCWriteU32(split, 116, 48);
            [split writeToFile:path atomically:NO];
            failures += LCExpect(!LCUpdaterPatchRPathsAtPath(path) &&
                                     [[NSData dataWithContentsOfFile:path]
                                         isEqualToData:split],
                                 @"rpath patch over split-info at commandsEnd refused");
            // Atom-info payload at commandsEnd: same rule.
            NSMutableData *atom = [split mutableCopy];
            LCWriteU32(atom, 104, 0x36); // LC_ATOM_INFO
            [atom writeToFile:path atomically:NO];
            failures += LCExpect(!LCUpdaterPatchRPathsAtPath(path) &&
                                     [[NSData dataWithContentsOfFile:path]
                                         isEqualToData:atom],
                                 @"rpath patch over atom-info at commandsEnd refused");
            [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        }
    }
    {
        // CodeDirectory shape (m4) + per-slice provenance
        // helpers (B1/B2). Synthetic staged/signed pair:
        // __LINKEDIT segment + LC_UUID + LC_RPATH, body
        // pattern, signing inserts LC_CODE_SIGNATURE into
        // header pad and appends the SuperBlob.
        NSMutableData *staged = [NSMutableData dataWithLength:4096];
        LCWriteU32(staged, 0, kMHMagic64);
        LCWriteU32(staged, 4, kCPUTypeARM64);
        LCWriteU32(staged, 12, kMHDylib);
        LCWriteU32(staged, 16, 3);
        LCWriteU32(staged, 20, 72 + 24 + 32);
        LCWriteU32(staged, 32, 0x19);
        LCWriteU32(staged, 36, 72);
        memcpy((unsigned char *)staged.mutableBytes + 40,
               "__LINKEDIT", 10);
        LCWriteU64(staged, 64, 4096); // vmsize
        LCWriteU64(staged, 80, 4096); // filesize
        LCWriteU32(staged, 104, 0x1b); // LC_UUID
        LCWriteU32(staged, 108, 24);
        for (int i = 0; i < 16; i++) {
            ((unsigned char *)staged.mutableBytes)[112 + i] =
                (unsigned char)(i + 1);
        }
        LCWriteU32(staged, 128, 0x8000001c); // LC_RPATH
        LCWriteU32(staged, 132, 32);
        LCWriteU32(staged, 136, 12);
        memcpy((unsigned char *)staged.mutableBytes + 140,
               "@loader_path", 13);
        unsigned char *stagedBytes = staged.mutableBytes;
        for (NSUInteger i = 176; i < 4096; i++) {
            stagedBytes[i] = (unsigned char)(i & 0xff);
        }
        NSMutableData *signedData = [NSMutableData dataWithLength:4096 + 96];
        [signedData replaceBytesInRange:NSMakeRange(0, 4096)
                              withBytes:staged.bytes length:4096];
        LCWriteU32(signedData, 16, 4);
        LCWriteU32(signedData, 20, 72 + 24 + 32 + 16);
        LCWriteU64(signedData, 64, 8192);       // __LINKEDIT vmsize grows
        LCWriteU64(signedData, 80, 4096 + 96);  // filesize grows
        LCWriteU32(signedData, 160, kLCCodeSignature);
        LCWriteU32(signedData, 164, 16);
        LCWriteU32(signedData, 168, 4096);
        LCWriteU32(signedData, 172, 96);
        LCWriteU32BE(signedData, 4096, 0xfade0cc0);
        LCWriteU32BE(signedData, 4100, 96);
        LCWriteU32BE(signedData, 4104, 1);
        LCWriteU32BE(signedData, 4108, 0);
        LCWriteU32BE(signedData, 4112, 20);
        NSUInteger cd = 4096 + 20;
        LCWriteU32BE(signedData, cd, 0xfade0c02);
        LCWriteU32BE(signedData, cd + 4, 76);
        LCWriteU32BE(signedData, cd + 8, 0x20000);
        LCWriteU32BE(signedData, cd + 16, 44);
        LCWriteU32BE(signedData, cd + 28, 1);
        LCWriteU32BE(signedData, cd + 32, 4096);
        unsigned char hashFields[4] = {32, 2, 0, 12};
        [signedData replaceBytesInRange:NSMakeRange(cd + 36, 4)
                              withBytes:hashFields length:4];
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(signedData.bytes, 4096, digest);
        [signedData replaceBytesInRange:NSMakeRange(cd + 44, sizeof(digest))
                              withBytes:digest length:sizeof(digest)];

        LCUpdaterMachOSliceInfo infos[2];
        NSUInteger infoCount =
            LCUpdaterMachOArm64SliceInfos(staged, infos, 2);
        failures += LCExpect(infoCount == 1 && infos[0].hasUUID &&
                                 infos[0].uuid[0] == 1 &&
                                 infos[0].uuid[15] == 16 &&
                                 infos[0].codeLimit == 0 &&
                                 infos[0].signatureSize == 0,
                             @"slice infos staged uuid, no signature");
        infoCount = LCUpdaterMachOArm64SliceInfos(signedData, infos, 2);
        failures += LCExpect(infoCount == 1 &&
                                 infos[0].codeLimit == 4096 &&
                                 infos[0].signatureOffset == 4096 &&
                                 infos[0].signatureSize == 96,
                             @"slice infos signed codeLimit range");
        NSArray *rpaths = LCUpdaterMachOArm64SliceRPaths(signedData);
        failures += LCExpect(rpaths.count == 1 &&
                                 [rpaths[0] isEqualToArray:@[@"@loader_path"]],
                             @"slice rpaths bounded extraction");
        failures += LCExpect(
            LCUpdaterMachOSignedContentMatchesStaged(staged, signedData),
            @"signed content matches staged");
        // Same UUID, different code: the B2 swap.
        NSMutableData *swapped = [signedData mutableCopy];
        ((unsigned char *)swapped.mutableBytes)[2048] ^= 0xff;
        failures += LCExpect(
            !LCUpdaterMachOSignedContentMatchesStaged(staged, swapped),
            @"signed content swap with copied UUID rejected");
        // Same UUID/code, different rpath.
        NSMutableData *rpathSwap = [signedData mutableCopy];
        ((unsigned char *)rpathSwap.mutableBytes)[140 + 12] = 'x';
        failures += LCExpect(
            !LCUpdaterMachOSignedContentMatchesStaged(staged, rpathSwap),
            @"signed rpath change rejected");
        // Unsigned "signed" side and thin/fat mismatch.
        failures += LCExpect(
            !LCUpdaterMachOSignedContentMatchesStaged(staged, staged),
            @"unsigned signed-side rejected");

        NSString *path = [NSTemporaryDirectory()
            stringByAppendingPathComponent:
                [NSString stringWithFormat:@"lc-cd-%@.dylib",
                                           NSUUID.UUID.UUIDString]];
        [signedData writeToFile:path atomically:NO];
        failures += LCExpect(LCUpdaterFileHasValidDylibCodeSignature(path),
                             @"synthetic signed dylib passes gate");
        // Alternate-only SuperBlob: no primary slot.
        NSMutableData *alternateOnly = [signedData mutableCopy];
        LCWriteU32BE(alternateOnly, 4108, 0x1000);
        [alternateOnly writeToFile:path atomically:NO];
        failures += LCExpect(!LCUpdaterFileHasValidDylibCodeSignature(path),
                             @"alternate-only CodeDirectory rejected");
        failures += LCExpect(
            LCUpdaterMachOArm64SliceInfos(alternateOnly, infos, 2) == 0,
            @"alternate-only slice infos rejected");
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    }
    {
        // Signed-vs-staged binding, merged-parser rules:
        // fat dual-sign / single-sign, count>=2 SuperBlob,
        // non-arm64 UUID rules, blob tails, fat gaps,
        // __LINKEDIT coverage/shrink, firstData equality.
        NSData *thinStaged = LCBindingSlice(
            kCPUTypeARM64, 0, 0x11, YES, NO, NO, NO);
        NSData *thinSigned = LCBindingSlice(
            kCPUTypeARM64, 0, 0x11, YES, YES, NO, NO);
        failures += LCExpect(
            LCUpdaterMachOSignedContentMatchesStaged(
                thinStaged, thinSigned),
            @"binding thin unsigned staged vs signed accepted");
        failures += LCExpect(
            LCUpdaterMachOSignedContentMatchesStaged(
                thinSigned, thinSigned),
            @"binding thin re-signed accepted");
        NSArray *exactRPaths =
            LCUpdaterMachOArm64SliceRPaths(thinSigned);
        failures += LCExpect(
            exactRPaths.count == 1 &&
                [exactRPaths[0] containsObject:
                    @"@executable_path/../../Tweaks"] &&
                [exactRPaths[0] containsObject:@"@loader_path"],
            @"binding slice rpaths exact pair extracted");
        // Count>=2 SuperBlob (primary CD + requirements,
        // CD length in the alternate-type range): the
        // normal signer shape a 12-byte index stride
        // misread into a rejection.
        NSData *count2Signed = LCBindingSlice(
            kCPUTypeARM64, 0, 0x11, YES, YES, YES, NO);
        LCUpdaterMachOSliceInfo count2Infos[2];
        failures += LCExpect(
            LCUpdaterMachOArm64SliceInfos(count2Signed,
                                          count2Infos, 2) == 1 &&
                count2Infos[0].codeLimit == 1024,
            @"binding count>=2 SuperBlob slice infos");
        failures += LCExpect(
            LCUpdaterMachOSignedContentMatchesStaged(
                thinStaged, count2Signed),
            @"binding count>=2 SuperBlob accepted");
        NSString *bindingPath = [NSTemporaryDirectory()
            stringByAppendingPathComponent:
                [NSString stringWithFormat:@"lc-binding-%@.dylib",
                                           NSUUID.UUID.UUIDString]];
        [count2Signed writeToFile:bindingPath atomically:NO];
        failures += LCExpect(
            LCUpdaterFileHasValidDylibCodeSignature(bindingPath),
            @"binding count>=2 SuperBlob passes gate");
        // hashOffset inside the version header: CD
        // version 0x20400 declares an 88-byte header, the
        // slots still start at 44.
        NSMutableData *hashInHeader = [count2Signed mutableCopy];
        LCWriteU32BE(hashInHeader, 1024 + 28 + 8, 0x20400);
        [hashInHeader writeToFile:bindingPath atomically:NO];
        failures += LCExpect(
            !LCUpdaterFileHasValidDylibCodeSignature(bindingPath),
            @"binding hashOffset inside CD header rejected");
        // SuperBlob index entry overlapping the CD entry.
        NSMutableData *indexOverlap = [count2Signed mutableCopy];
        LCWriteU32BE(indexOverlap, 1024 + 24, 28);
        [indexOverlap writeToFile:bindingPath atomically:NO];
        failures += LCExpect(
            !LCUpdaterFileHasValidDylibCodeSignature(bindingPath) &&
                LCUpdaterMachOArm64SliceInfos(indexOverlap,
                                              count2Infos, 2) == 0,
            @"binding SuperBlob index overlap rejected");
        // SHA-1-only CodeDirectory with a correct hash.
        NSMutableData *sha1Only = [thinSigned mutableCopy];
        unsigned char sha1Fields[4] = {20, 1, 0, 12};
        [sha1Only replaceBytesInRange:NSMakeRange(1024 + 20 + 36, 4)
                            withBytes:sha1Fields length:4];
        unsigned char sha1Digest[CC_SHA1_DIGEST_LENGTH];
        CC_SHA1(sha1Only.bytes, 1024, sha1Digest);
        [sha1Only replaceBytesInRange:
                      NSMakeRange(1024 + 20 + 44, sizeof(sha1Digest))
                            withBytes:sha1Digest
                               length:sizeof(sha1Digest)];
        [sha1Only writeToFile:bindingPath atomically:NO];
        failures += LCExpect(
            !LCUpdaterFileHasValidDylibCodeSignature(bindingPath),
            @"binding SHA-1-only CodeDirectory rejected");
        [[NSFileManager defaultManager] removeItemAtPath:bindingPath
                                                   error:nil];
        // Blob-after nonzero tail, and staged nonzero tail
        // the signed blob offset would truncate.
        NSMutableData *tailSigned = [thinSigned mutableCopy];
        [tailSigned increaseLengthBy:16];
        ((unsigned char *)tailSigned.mutableBytes)
            [tailSigned.length - 1] = 0x5a;
        failures += LCExpect(
            !LCUpdaterMachOSignedContentMatchesStaged(
                thinStaged, tailSigned),
            @"binding nonzero tail after blob rejected");
        NSMutableData *tailStaged = [thinStaged mutableCopy];
        [tailStaged increaseLengthBy:1024];
        ((unsigned char *)tailStaged.mutableBytes)[1500] = 0x5a;
        failures += LCExpect(
            !LCUpdaterMachOSignedContentMatchesStaged(
                tailStaged, thinSigned),
            @"binding staged nonzero tail not truncated");
        // __LINKEDIT shrink covering the blob is signing;
        // not covering it is not.
        NSMutableData *bigLinkeditStaged = [thinSigned mutableCopy];
        [bigLinkeditStaged setLength:512 + 8192];
        // __LINKEDIT is the second command at 32+152.
        LCWriteU64(bigLinkeditStaged, 32 + 152 + 32, 8192);
        LCWriteU64(bigLinkeditStaged, 32 + 152 + 48, 8192);
        failures += LCExpect(
            LCUpdaterMachOSignedContentMatchesStaged(
                bigLinkeditStaged, thinSigned),
            @"binding LINKEDIT shrink covering blob accepted");
        NSMutableData *shortLinkedit = [thinSigned mutableCopy];
        LCWriteU64(shortLinkedit, 32 + 152 + 32, 512);
        LCWriteU64(shortLinkedit, 32 + 152 + 48, 512);
        failures += LCExpect(
            !LCUpdaterMachOSignedContentMatchesStaged(
                thinStaged, shortLinkedit),
            @"binding LINKEDIT not covering blob rejected");
        // Added signature command over zero-filled section
        // data starting exactly at commandsEnd.
        NSData *sectionStaged = LCBindingSlice(
            kCPUTypeARM64, 0, 0x11, YES, NO, NO, YES);
        NSData *sectionSigned = LCBindingSlice(
            kCPUTypeARM64, 0, 0x11, YES, YES, NO, YES);
        failures += LCExpect(
            !LCUpdaterMachOSignedContentMatchesStaged(
                sectionStaged, sectionSigned),
            @"binding added command over section at commandsEnd rejected");
        // Fat: signer signs both slices, or only arm64.
        NSData *x86Staged = LCBindingSlice(
            kCPUTypeX8664, 3, 0x33, YES, NO, NO, NO);
        NSData *x86Signed = LCBindingSlice(
            kCPUTypeX8664, 3, 0x33, YES, YES, NO, NO);
        NSData *fatStaged = LCBindingFat(thinStaged, x86Staged);
        failures += LCExpect(
            LCUpdaterMachOSignedContentMatchesStaged(
                fatStaged, LCBindingFat(thinSigned, x86Signed)),
            @"binding fat dual-signed accepted");
        failures += LCExpect(
            LCUpdaterMachOSignedContentMatchesStaged(
                fatStaged, LCBindingFat(thinSigned, x86Staged)),
            @"binding fat arm64-only signed accepted");
        failures += LCExpect(
            !LCUpdaterMachOSignedContentMatchesStaged(
                fatStaged, LCBindingFat(thinStaged, x86Signed)),
            @"binding fat arm64 unsigned rejected");
        NSMutableData *x86Flipped = [x86Signed mutableCopy];
        ((unsigned char *)x86Flipped.mutableBytes)[700] ^= 0xff;
        failures += LCExpect(
            !LCUpdaterMachOSignedContentMatchesStaged(
                fatStaged, LCBindingFat(thinSigned, x86Flipped)),
            @"binding fat second slice flip rejected");
        // Non-arm64 slice without UUID, signed: accepted;
        // UUID present on both sides but different: no.
        NSData *x86NoUUIDStaged = LCBindingSlice(
            kCPUTypeX8664, 3, 0, NO, NO, NO, NO);
        NSData *x86NoUUIDSigned = LCBindingSlice(
            kCPUTypeX8664, 3, 0, NO, YES, NO, NO);
        failures += LCExpect(
            LCUpdaterMachOSignedContentMatchesStaged(
                LCBindingFat(thinStaged, x86NoUUIDStaged),
                LCBindingFat(thinSigned, x86NoUUIDSigned)),
            @"binding fat non-arm64 no UUID dual-signed accepted");
        NSData *x86WrongUUID = LCBindingSlice(
            kCPUTypeX8664, 3, 0x44, YES, YES, NO, NO);
        failures += LCExpect(
            !LCUpdaterMachOSignedContentMatchesStaged(
                fatStaged, LCBindingFat(thinSigned, x86WrongUUID)),
            @"binding fat non-arm64 UUID mismatch rejected");
        // Nonzero fat gap bytes bind to nothing: rejected
        // on either side.
        NSMutableData *gapSigned =
            [LCBindingFat(thinSigned, x86Signed) mutableCopy];
        ((unsigned char *)gapSigned.mutableBytes)[2000] = 0x5a;
        failures += LCExpect(
            !LCUpdaterMachOSignedContentMatchesStaged(
                fatStaged, gapSigned),
            @"binding fat signed gap nonzero rejected");
        NSMutableData *gapStaged = [fatStaged mutableCopy];
        ((unsigned char *)gapStaged.mutableBytes)[8000] = 0x5a;
        failures += LCExpect(
            !LCUpdaterMachOSignedContentMatchesStaged(
                gapStaged, LCBindingFat(thinSigned, x86Signed)),
            @"binding fat staged gap nonzero rejected");
        // Unterminated rpath: bounded parse fails whole.
        NSMutableData *unterminated = [thinSigned mutableCopy];
        memset((unsigned char *)unterminated.mutableBytes +
                   32 + 152 + 72 + 24 + 48 + 12,
               'A', 20);
        failures += LCExpect(
            LCUpdaterMachOArm64SliceRPaths(unterminated) == nil &&
                !LCUpdaterMachOSignedContentMatchesStaged(
                    thinStaged, unterminated),
            @"binding unterminated rpath rejected");
    }
    {
        // Post-signing dylib gate (F2): the signer's success
        // boolean used to be enough. Only a dylib with an
        // in-bounds LC_CODE_SIGNATURE, in-bounds segments, and
        // matching CodeDirectory page hashes may validate.
        NSFileManager *fixtureFM = [NSFileManager defaultManager];
        NSString *fixtureDir = [NSTemporaryDirectory()
            stringByAppendingPathComponent:
                [NSString stringWithFormat:
                    @"lcappupdater-signed-dylib-%@",
                    NSUUID.UUID.UUIDString]];
        [fixtureFM createDirectoryAtPath:fixtureDir
             withIntermediateDirectories:YES attributes:nil error:nil];
        struct {
            __unsafe_unretained NSString *name;
            __unsafe_unretained NSData *data;
            BOOL valid;
        } cases[] = {
            {@"valid", LCSignedDylibFixture(kMHDylib, 4096, YES, NO), YES},
            {@"tampered", LCSignedDylibFixture(kMHDylib, 4096, YES, YES), NO},
            {@"unsigned", LCSignedDylibFixture(kMHDylib, 4096, NO, NO), NO},
            {@"segment-out-of-bounds",
             LCSignedDylibFixture(kMHDylib, 8192, YES, NO), NO},
            {@"executable-filetype",
             LCSignedDylibFixture(kMHExecutable, 4096, YES, NO), NO},
        };
        NSString *validPath = nil;
        for (NSUInteger i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
            NSString *path = [fixtureDir
                stringByAppendingPathComponent:cases[i].name];
            BOOL wrote = [cases[i].data writeToFile:path atomically:YES];
            BOOL valid = wrote &&
                LCUpdaterFileHasValidDylibCodeSignature(path);
            if (valid != cases[i].valid) {
                failures += LCFail([NSString stringWithFormat:
                    @"signed dylib fixture %@", cases[i].name]);
            } else {
                failures += LCPass([NSString stringWithFormat:
                    @"signed dylib fixture %@", cases[i].name]);
            }
            if (i == 0) {
                validPath = path;
            }
        }
        // The same bytes are not an executable, and a symlink
        // to a valid signed dylib is not the dylib.
        NSString *linkedPath = [fixtureDir
            stringByAppendingPathComponent:@"linked"];
        BOOL linked = validPath &&
            [fixtureFM createSymbolicLinkAtPath:linkedPath
                            withDestinationPath:validPath error:nil];
        if (!validPath ||
            LCUpdaterFileHasValidCodeSignature(validPath) ||
            !linked ||
            LCUpdaterFileHasValidDylibCodeSignature(linkedPath) ||
            LCUpdaterFileHasValidDylibCodeSignature(
                @"/path/that/does/not/exist")) {
            failures += LCFail(@"signed dylib filetype/symlink/missing gates");
        } else {
            failures += LCPass(@"signed dylib filetype/symlink/missing gates");
        }
        [fixtureFM removeItemAtPath:fixtureDir error:nil];
    }
#if defined(__arm64__)
    // Real Darwin code-signature check on the macOS test host: /bin/ls is a
    // fat binary whose arm64 slices are signed by Apple and accepted by the
    // kernel. This exercises F_ADDFILESIGS_RETURN / F_CHECK_LV with actual
    // slice and signature offsets, not only the user-space parser.
    if (!LCUpdaterFileHasValidCodeSignature(@"/bin/ls")) {
        failures += LCFail(@"kernel accepts real signed fat arm64 Mach-O");
    } else {
        failures += LCPass(@"kernel accepts real signed fat arm64 Mach-O");
    }
    LCDiagnoseSignedExecutable(@"/bin/ls", @"bin-ls");
    // The test binary itself is a thin arm64 Mach-O with a linker-signed
    // ad-hoc signature, matching the thin slice path as well.
    NSString *selfExecutable = [NSBundle mainBundle].executablePath;
    if (!selfExecutable.length || !LCUpdaterFileHasValidCodeSignature(selfExecutable)) {
        failures += LCFail(@"kernel accepts thin arm64 ad-hoc signed Mach-O");
    } else {
        failures += LCPass(@"kernel accepts thin arm64 ad-hoc signed Mach-O");
    }
    if (selfExecutable.length) {
        LCDiagnoseSignedExecutable(selfExecutable, @"self");
    }

    // A regular signed dylib is a valid Mach-O with a kernel-acceptable
    // signature, but it is not an executable and must never confirm an
    // install. Xcode ships this signed universal dylib for the host.
    NSString *signedDylibPath = LCActiveSignedDylibFixturePath();
    NSFileManager *fm = [NSFileManager defaultManager];
    if (!signedDylibPath.length || ![fm fileExistsAtPath:signedDylibPath]) {
        failures += LCFail(@"signed dylib fixture available");
    } else if (LCUpdaterFileHasValidCodeSignature(signedDylibPath)) {
        failures += LCFail(@"signed non-executable dylib is rejected");
    } else {
        failures += LCPass(@"signed non-executable dylib is rejected");
    }
    // The dylib validator must accept that same real signed
    // universal dylib: real segment tables and CodeDirectories,
    // not only the synthetic fixture above.
    if (!signedDylibPath.length ||
        !LCUpdaterFileHasValidDylibCodeSignature(signedDylibPath)) {
        failures += LCFail(@"real signed dylib passes dylib signature gate");
    } else {
        failures += LCPass(@"real signed dylib passes dylib signature gate");
    }

    NSString *tempRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lcappupdater-macho-fixtures-%@", NSUUID.UUID.UUIDString]];
    NSString *applicationsRoot = [tempRoot stringByAppendingPathComponent:@"Applications"];
    NSString *goodBundle = [applicationsRoot stringByAppendingPathComponent:@"Good.app"];
    [fm createDirectoryAtPath:goodBundle withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *goodExecutable = [goodBundle stringByAppendingPathComponent:@"Good"];
    BOOL copiedGoodExecutable = selfExecutable.length &&
        [fm copyItemAtPath:selfExecutable toPath:goodExecutable error:nil];

    NSString *tamperDir = [tempRoot stringByAppendingPathComponent:@"Tamper"];
    [fm createDirectoryAtPath:tamperDir withIntermediateDirectories:YES attributes:nil error:nil];
    failures += LCExpect(selfExecutable.length &&
                         LCTamperedCopyIsRejected(selfExecutable,
                                                  [tamperDir stringByAppendingPathComponent:@"thin-tampered"],
                                                  [tamperDir stringByAppendingPathComponent:@"thin-untouched"]),
                         @"tampered thin signed executable is rejected, untouched copy stays valid");
    failures += LCExpect(LCTamperedCopyIsRejected(@"/bin/ls",
                                                  [tamperDir stringByAppendingPathComponent:@"fat-tampered"],
                                                  [tamperDir stringByAppendingPathComponent:@"fat-untouched"]),
                         @"tampered fat signed executable is rejected, untouched copy stays valid");
    BOOL bundleValid = copiedGoodExecutable &&
        LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"Good.app", @"Good") &&
        !LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"Good.app", @"../Good") &&
        !LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"Good.app", @".") &&
        !LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"Good.app", @"/bin/ls");
    if (!bundleValid) {
        fprintf(stderr, "DIAG bundle: copiedGoodExecutable=%d\n", (int)copiedGoodExecutable);
        LCDiagnoseSignedExecutable(goodExecutable, @"bundle-good");
    }
    failures += LCExpect(bundleValid,
                         @"bundle validator accepts a regular signed MH_EXECUTE and rejects escaping names");

    NSString *symlinkExecutable = @"/bin/ls";
    NSString *linkedExecutablePath = [tempRoot stringByAppendingPathComponent:@"linked-executable"];
    [fm createSymbolicLinkAtPath:linkedExecutablePath withDestinationPath:symlinkExecutable error:nil];
    failures += LCExpect(!LCUpdaterFileHasValidCodeSignature(linkedExecutablePath),
                         @"file validator rejects a symlink pointing to a signed executable");
    NSString *symlinkExecBundle = [applicationsRoot stringByAppendingPathComponent:@"SymlinkExec.app"];
    [fm createDirectoryAtPath:symlinkExecBundle withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *symlinkExecInBundle = [symlinkExecBundle stringByAppendingPathComponent:@"Run"];
    [fm createSymbolicLinkAtPath:symlinkExecInBundle withDestinationPath:symlinkExecutable error:nil];
    failures += LCExpect(!LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"SymlinkExec.app", @"Run"),
                         @"bundle validator rejects a symlinked main executable to signed /bin/ls");

    NSString *symlinkBundle = [applicationsRoot stringByAppendingPathComponent:@"SymlinkBundle.app"];
    [fm createSymbolicLinkAtPath:symlinkBundle withDestinationPath:goodBundle error:nil];
    NSString *linkedApplicationsDir = [applicationsRoot stringByAppendingPathComponent:@"LinkedApps"];
    [fm createSymbolicLinkAtPath:linkedApplicationsDir withDestinationPath:applicationsRoot error:nil];
    failures += LCExpect(!LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"SymlinkBundle.app", @"Good") &&
                         !LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"LinkedApps/Good.app", @"Good"),
                         @"bundle validator rejects symlinked bundle entries and intermediate paths");

    NSString *fifoExecutable = [tempRoot stringByAppendingPathComponent:@"fifo-executable"];
    BOOL madeFifo = mkfifo(fifoExecutable.fileSystemRepresentation, 0600) == 0;
    failures += LCExpect(madeFifo && !LCUpdaterFileHasValidCodeSignature(fifoExecutable),
                         @"file validator rejects a FIFO without blocking");
    NSString *fifoBundle = [applicationsRoot stringByAppendingPathComponent:@"FifoExec.app"];
    [fm createDirectoryAtPath:fifoBundle withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *fifoInBundle = [fifoBundle stringByAppendingPathComponent:@"Run"];
    BOOL madeBundleFifo = mkfifo(fifoInBundle.fileSystemRepresentation, 0600) == 0;
    failures += LCExpect(madeBundleFifo &&
                         !LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"FifoExec.app", @"Run"),
                         @"bundle validator rejects a FIFO main executable without blocking");

    if (!signedDylibPath.length || ![fm fileExistsAtPath:signedDylibPath]) {
        failures += LCFail(@"signed dylib bundle fixture available");
    } else {
        NSString *dylibBundle = [applicationsRoot stringByAppendingPathComponent:@"DylibExec.app"];
        [fm createDirectoryAtPath:dylibBundle withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *dylibAsExecutable = [dylibBundle stringByAppendingPathComponent:@"Run"];
        BOOL copiedDylib = [fm copyItemAtPath:signedDylibPath toPath:dylibAsExecutable error:nil];
        failures += LCExpect(copiedDylib &&
                             !LCUpdaterFileHasValidCodeSignature(dylibAsExecutable) &&
                             !LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"DylibExec.app", @"Run"),
                             @"signed dylib regular file is rejected as bundle main executable");
    }
    [fm removeItemAtPath:tempRoot error:nil];
#endif
    return failures == 0 ? 0 : 1;
}
