// LCAppUpdater — macOS tests for strict Mach-O dylib validation.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterMachO.h"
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

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

// LCExpect and the signed-executable helpers below are only
// used by the __arm64__ host checks in main; on x86_64 hosts
// (Intel CI runners) they would be unused-function errors
// under -Werror.
#if defined(__arm64__)
static int LCExpect(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}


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
