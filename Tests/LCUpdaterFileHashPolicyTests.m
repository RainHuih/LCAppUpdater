// LCAppUpdater — host tests for streaming file SHA-256:
// known vectors, fail-closed on missing/symlink/directory,
// descriptor form hashes the same inode.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterFileHashPolicy.h"
#import <fcntl.h>
#import <unistd.h>

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", name); failures++; } \
    else { NSLog(@"PASS: %s", name); } \
} while (0)

int main(void) {
    @autoreleasepool {
        NSString *dir = [NSTemporaryDirectory()
            stringByAppendingPathComponent:
                [NSString stringWithFormat:@"lchash-%@",
                    [NSUUID UUID].UUIDString]];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        NSString *abc = [dir stringByAppendingPathComponent:@"abc"];
        [@"abc" writeToFile:abc atomically:YES
                   encoding:NSUTF8StringEncoding error:nil];
        // SHA-256("abc"), FIPS 180-4 example.
        CHECK([LCSHA256HexOfFileAtPath(abc) isEqualToString:
                  @"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"],
              "sha256 abc vector");
        NSString *empty = [dir stringByAppendingPathComponent:@"empty"];
        [@"" writeToFile:empty atomically:YES
                encoding:NSUTF8StringEncoding error:nil];
        CHECK([LCSHA256HexOfFileAtPath(empty) isEqualToString:
                  @"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"],
              "sha256 empty vector");

        // Descriptor form: same result, rewinds first.
        int fd = open(abc.fileSystemRepresentation, O_RDONLY);
        CHECK(fd >= 0, "open abc");
        if (fd >= 0) {
            lseek(fd, 2, SEEK_SET);
            CHECK([LCSHA256HexOfFileDescriptor(fd) isEqualToString:
                      LCSHA256HexOfFileAtPath(abc)],
                  "descriptor hash matches path hash");
            close(fd);
        }
        CHECK(LCSHA256HexOfFileDescriptor(-1) == nil,
              "descriptor -1 nil");

        // Fail closed.
        CHECK(LCSHA256HexOfFileAtPath(nil) == nil, "nil path nil");
        CHECK(LCSHA256HexOfFileAtPath(@"") == nil, "empty path nil");
        CHECK(LCSHA256HexOfFileAtPath(
                  [dir stringByAppendingPathComponent:@"missing"]) == nil,
              "missing file nil");
        CHECK(LCSHA256HexOfFileAtPath(dir) == nil, "directory nil");
        NSString *link = [dir stringByAppendingPathComponent:@"link"];
        [[NSFileManager defaultManager] createSymbolicLinkAtPath:link
                                             withDestinationPath:abc
                                                           error:nil];
        CHECK(LCSHA256HexOfFileAtPath(link) == nil, "symlink nil");

        [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
        if (failures) {
            NSLog(@"%d failures", failures);
            return 1;
        }
        NSLog(@"all file-hash tests passed");
        return 0;
    }
}
