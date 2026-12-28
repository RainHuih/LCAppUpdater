// LCAppUpdater — .deb extraction tests (D06).
#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterDeb.h"
#import <zlib.h>
static int failures = 0;
#define CHECK(c) do { if (!(c)) { failures++; fprintf(stderr, "FAIL: line %d %s\n", __LINE__, #c); } } while (0)

// One ar member with a caller-supplied raw size field (nil =
// the true size, left-justified as ar writes it).
static void AppendArMember(NSMutableData *deb, NSString *name,
                           NSData *data, NSString *rawSize) {
    char header[61];
    memset(header, ' ', 60);
    header[60] = '\0';
    const char *nameBytes = name.UTF8String;
    memcpy(header, nameBytes, MIN(strlen(nameBytes), (size_t)16));
    NSString *sizeText = rawSize ?:
        [NSString stringWithFormat:@"%lu", (unsigned long)data.length];
    memcpy(header + 48, sizeText.UTF8String,
           MIN(strlen(sizeText.UTF8String), (size_t)10));
    header[58] = '`';
    header[59] = '\n';
    [deb appendBytes:header length:60];
    [deb appendData:data];
    if (data.length % 2) { [deb appendBytes:"\n" length:1]; }
}

static void AppendTarEntry(NSMutableData *tar, NSString *name,
                           char typeflag, NSData *data,
                           NSString *rawSizeField);

// Valid identity members every real .deb carries:
// debian-binary "2.0" + control.tar with Package/Version/
// Architecture. Extraction refuses a package without them.
static void AppendIdentityMembers(NSMutableData *deb) {
    AppendArMember(deb, @"debian-binary/",
                   [@"2.0\n" dataUsingEncoding:
                       NSUTF8StringEncoding], nil);
    NSMutableData *controlTar = [NSMutableData data];
    AppendTarEntry(controlTar, @"./control", '0',
                   [@"Package: com.example.foo\n"
                    @"Version: 1.2.3\n"
                    @"Architecture: iphoneos-arm64\n"
                       dataUsingEncoding:NSUTF8StringEncoding],
                   nil);
    [controlTar appendData:[NSMutableData dataWithLength:1024]];
    AppendArMember(deb, @"control.tar/", controlTar, nil);
}

static NSMutableData *DebWithTar(NSData *tar) {
    NSMutableData *deb = [NSMutableData dataWithBytes:"!<arch>\n" length:8];
    AppendIdentityMembers(deb);
    AppendArMember(deb, @"data.tar/", tar, nil);
    return deb;
}

// One tar entry: 512-byte header + data padded to 512.
// rawSizeField overrides the octal size field verbatim.
static void AppendTarEntry(NSMutableData *tar, NSString *name,
                           char typeflag, NSData *data,
                           NSString *rawSizeField) {
    NSMutableData *header = [NSMutableData dataWithLength:512];
    uint8_t *h = header.mutableBytes;
    const char *nameBytes = name.UTF8String;
    memcpy(h, nameBytes, MIN(strlen(nameBytes), (size_t)100));
    NSString *sizeText = rawSizeField ?:
        [NSString stringWithFormat:@"%011lo", (unsigned long)data.length];
    memcpy(h + 124, sizeText.UTF8String,
           MIN(strlen(sizeText.UTF8String), (size_t)12));
    h[156] = (uint8_t)typeflag;
    memcpy(h + 257, "ustar", 5);
    [tar appendData:header];
    [tar appendData:data];
    NSUInteger pad = (512 - (data.length % 512)) % 512;
    [tar appendData:[NSMutableData dataWithLength:pad]];
}

static NSData *TarWithDylib(NSString *name, char typeflag) {
    NSMutableData *tar = [NSMutableData data];
    AppendTarEntry(tar, name, typeflag,
                   [@"macho" dataUsingEncoding:NSUTF8StringEncoding], nil);
    [tar appendData:[NSMutableData dataWithLength:1024]];
    return tar;
}

// One gzip member wrapping data (zlib gzip wrapper).
static NSData *GzipMember(NSData *data) {
    z_stream stream;
    memset(&stream, 0, sizeof(stream));
    if (deflateInit2(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED,
                     15 + 16, 8, Z_DEFAULT_STRATEGY) != Z_OK) {
        return nil;
    }
    NSMutableData *out = [NSMutableData data];
    uint8_t buffer[4096];
    stream.next_in = (Bytef *)data.bytes;
    stream.avail_in = (uInt)data.length;
    int result;
    do {
        stream.next_out = buffer;
        stream.avail_out = sizeof(buffer);
        result = deflate(&stream, Z_FINISH);
        NSUInteger produced = sizeof(buffer) - stream.avail_out;
        if (produced) {
            [out appendBytes:buffer length:produced];
        }
    } while (result == Z_OK);
    deflateEnd(&stream);
    return result == Z_STREAM_END ? out : nil;
}

static NSMutableData *DebWithGzip(NSData *gzip) {
    NSMutableData *deb = [NSMutableData dataWithBytes:"!<arch>\n" length:8];
    AppendIdentityMembers(deb);
    AppendArMember(deb, @"data.tar.gz/", gzip, nil);
    return deb;
}

static BOOL ExtractsOne(NSData *deb, NSString *baseName) {
    NSError *error = nil;
    NSArray *paths = LCUpdaterDebExtractDylibs(deb, &error);
    BOOL ok = paths.count == 1 &&
        [[paths.firstObject lastPathComponent] isEqualToString:baseName];
    if (paths.count) {
        [[NSFileManager defaultManager]
            removeItemAtPath:[paths.firstObject
                stringByDeletingLastPathComponent] error:nil];
    }
    return ok;
}
int main(void) {
    @autoreleasepool {
        NSError *error = nil;
        CHECK((LCUpdaterDebExtractDylibs([NSData data], &error) == nil));
        CHECK(error != nil);
        error = nil;
        CHECK((LCUpdaterDebExtractDylibs([@"not an archive" dataUsingEncoding:NSUTF8StringEncoding], &error) == nil));
        // ar magic but no data member
        NSMutableData *ar = [NSMutableData dataWithBytes:"!<arch>\n" length:8];
        error = nil;
        CHECK((LCUpdaterDebExtractDylibs(ar, &error) == nil));
        // tar GNU longname over the 4096 cap is corrupt, not a
        // multi-MB name allocation.
        {
            NSMutableData *tar = [NSMutableData dataWithLength:512];
            uint8_t *h = tar.mutableBytes;
            memcpy(h, "././@LongLink", 13);
            memcpy(h + 124, "00000011610\0", 12); // octal 5000
            h[156] = 'L';
            [tar appendData:[NSMutableData dataWithLength:5120]];
            NSMutableData *deb = [NSMutableData dataWithBytes:"!<arch>\n" length:8];
            char header[61];
            snprintf(header, sizeof(header),
                     "data.tar/       %-12s%-6s%-6s%-8s%-10lu`\n",
                     "0", "0", "0", "100644",
                     (unsigned long)tar.length);
            [deb appendBytes:header length:60];
            [deb appendData:tar];
            if (tar.length % 2) { [deb appendBytes:"\n" length:1]; }
            error = nil;
            CHECK((LCUpdaterDebExtractDylibs(deb, &error) == nil));
            CHECK(error != nil);
        }
        // Plain-tar dylib extraction, type '7' contiguous
        // file, and a trailing slash on a regular entry.
        CHECK(ExtractsOne(DebWithTar(TarWithDylib(
                  @"Library/Tweaks/Foo.dylib", '0')), @"Foo.dylib"));
        CHECK(ExtractsOne(DebWithTar(TarWithDylib(
                  @"Foo.dylib", '7')), @"Foo.dylib"));
        CHECK(ExtractsOne(DebWithTar(TarWithDylib(
                  @"Foo.dylib/", '0')), @"Foo.dylib"));
        // A bare ".dylib" name is not a dylib file name.
        error = nil;
        CHECK(LCUpdaterDebExtractDylibs(
                  DebWithTar(TarWithDylib(@".dylib", '0')),
                  &error) == nil &&
              error.code == LCUpdaterDebErrorNoDylib);
        // Pax 'x' path override supplies the real long name;
        // the ustar header name alone has no .dylib suffix.
        {
            NSString *record = @"30 path=Library/Foo.dylib\n";
            // Fix the record length prefix to the true length.
            NSUInteger bodyLength = record.length - 3;
            record = [NSString stringWithFormat:@"%lu %@",
                      (unsigned long)(bodyLength + 3),
                      [record substringFromIndex:3]];
            NSMutableData *tar = [NSMutableData data];
            AppendTarEntry(tar, @"PaxHeaders/Foo", 'x',
                           [record dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            AppendTarEntry(tar, @"Library/Foo", '0',
                           [@"macho" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            [tar appendData:[NSMutableData dataWithLength:1024]];
            CHECK(ExtractsOne(DebWithTar(tar), @"Foo.dylib"));
        }
        // Strict ar size: "12 34" must not read as 12 and
        // desync the member walk.
        {
            NSMutableData *deb =
                [NSMutableData dataWithBytes:"!<arch>\n" length:8];
            AppendArMember(deb, @"data.tar/",
                           TarWithDylib(@"Foo.dylib", '0'),
                           @"12 34");
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(deb, &error) == nil &&
                  error.code == LCUpdaterDebErrorCorruptArchive);
        }
        // BSD "#1/12x" is corrupt, not name length 12.
        {
            NSMutableData *deb =
                [NSMutableData dataWithBytes:"!<arch>\n" length:8];
            AppendArMember(deb, @"#1/12x",
                           [@"data.tar/xxx" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(deb, &error) == nil &&
                  error.code == LCUpdaterDebErrorCorruptArchive);
        }
        // "/SYM64/" is a symbol-table member to skip, never
        // GNU string-table offset 0 (which here names the
        // data member: misreading it would extract the
        // symbol table as the tar).
        {
            NSMutableData *deb =
                [NSMutableData dataWithBytes:"!<arch>\n" length:8];
            AppendIdentityMembers(deb);
            AppendArMember(deb, @"//",
                           [@"data.tar/\n" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            AppendArMember(deb, @"/SYM64/",
                           [@"junk" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            AppendArMember(deb, @"/0",
                           TarWithDylib(@"Foo.dylib", '0'), nil);
            CHECK(ExtractsOne(deb, @"Foo.dylib"));
        }
        // A numeric GNU name reference with no string table
        // is corrupt, not a member to skip silently.
        {
            NSMutableData *deb =
                [NSMutableData dataWithBytes:"!<arch>\n" length:8];
            AppendArMember(deb, @"/0",
                           TarWithDylib(@"Foo.dylib", '0'), nil);
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(deb, &error) == nil &&
                  error.code == LCUpdaterDebErrorCorruptArchive);
        }
        // Tar octal size with padding between digits is
        // corrupt, not a smaller size that desyncs the walk.
        {
            NSMutableData *tar = [NSMutableData data];
            AppendTarEntry(tar, @"Foo.dylib", '0',
                           [@"macho" dataUsingEncoding:
                               NSUTF8StringEncoding],
                           @"0000000001 2");
            [tar appendData:[NSMutableData dataWithLength:1024]];
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(DebWithTar(tar),
                                            &error) == nil &&
                  error.code == LCUpdaterDebErrorCorruptArchive);
        }
        // NFC/NFD twins are one file on APFS: extraction
        // dedupe must treat them as the same name, or the
        // second twin overwrites the first in the temp dir.
        {
            NSMutableData *tar = [NSMutableData data];
            AppendTarEntry(tar, @"Caf\u00e9.dylib", '0',
                           [@"nfc" dataUsingEncoding:NSUTF8StringEncoding],
                           nil);
            AppendTarEntry(tar, @"Cafe\u0301.dylib", '0',
                           [@"nfd" dataUsingEncoding:NSUTF8StringEncoding],
                           nil);
            [tar appendData:[NSMutableData dataWithLength:1024]];
            error = nil;
            NSArray *paths = LCUpdaterDebExtractDylibs(
                DebWithTar(tar), &error);
            CHECK(paths.count == 2);
            if (paths.count == 2) {
                NSString *key0 = [[paths[0] lastPathComponent]
                    precomposedStringWithCanonicalMapping]
                    .lowercaseString;
                NSString *key1 = [[paths[1] lastPathComponent]
                    precomposedStringWithCanonicalMapping]
                    .lowercaseString;
                CHECK(![key0 isEqualToString:key1]);
                CHECK([key0 hasSuffix:@"-2.dylib"] ||
                      [key1 hasSuffix:@"-2.dylib"]);
                for (NSString *path in paths) {
                    CHECK([[NSFileManager defaultManager]
                        fileExistsAtPath:path]);
                }
                [[NSFileManager defaultManager]
                    removeItemAtPath:[paths.firstObject
                        stringByDeletingLastPathComponent] error:nil];
            }
        }
        // Multi-member gzip: the tar split across two
        // concatenated members must extract whole; stopping
        // at the first member dropped the second half.
        {
            NSData *tar = TarWithDylib(@"Library/Tweaks/Foo.dylib",
                                       '0');
            NSUInteger split = tar.length / 2;
            NSMutableData *gzip = [NSMutableData data];
            [gzip appendData:GzipMember(
                [tar subdataWithRange:NSMakeRange(0, split)])];
            [gzip appendData:GzipMember(
                [tar subdataWithRange:
                    NSMakeRange(split, tar.length - split)])];
            CHECK(ExtractsOne(DebWithGzip(gzip), @"Foo.dylib"));
            // Trailing garbage after the last member is
            // corrupt, not ignored.
            [gzip appendBytes:"junk" length:4];
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(DebWithGzip(gzip),
                                            &error) == nil &&
                  error.code == LCUpdaterDebErrorCorruptArchive);
        }
        // Identity: proven package/version/architecture.
        {
            error = nil;
            LCUpdaterDebIdentity *identity =
                LCUpdaterDebReadIdentity(
                    DebWithTar(TarWithDylib(@"Foo.dylib", '0')),
                    &error);
            CHECK(identity != nil);
            CHECK([identity.package
                isEqualToString:@"com.example.foo"]);
            CHECK([identity.version isEqualToString:@"1.2.3"]);
            CHECK([identity.architecture
                isEqualToString:@"iphoneos-arm64"]);
        }
        // No identity members: a bare ar+tar is not a .deb.
        {
            NSMutableData *deb =
                [NSMutableData dataWithBytes:"!<arch>\n" length:8];
            AppendArMember(deb, @"data.tar/",
                           TarWithDylib(@"Foo.dylib", '0'), nil);
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(deb, &error) == nil);
            CHECK(LCUpdaterDebReadIdentity(deb, &error) == nil);
        }
        // Duplicate data member: ambiguous payload, refused.
        {
            NSMutableData *deb = DebWithTar(
                TarWithDylib(@"Foo.dylib", '0'));
            AppendArMember(deb, @"data.tar/",
                           TarWithDylib(@"Bar.dylib", '0'), nil);
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(deb, &error) == nil &&
                  error.code == LCUpdaterDebErrorCorruptArchive);
        }
        // Wrong architecture: identity not loadable here.
        {
            NSMutableData *deb =
                [NSMutableData dataWithBytes:"!<arch>\n" length:8];
            AppendArMember(deb, @"debian-binary/",
                           [@"2.0\n" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            NSMutableData *controlTar = [NSMutableData data];
            AppendTarEntry(controlTar, @"./control", '0',
                           [@"Package: com.example.foo\n"
                            @"Version: 1.0\n"
                            @"Architecture: amd64\n"
                               dataUsingEncoding:
                                   NSUTF8StringEncoding],
                           nil);
            [controlTar appendData:
                [NSMutableData dataWithLength:1024]];
            AppendArMember(deb, @"control.tar/", controlTar, nil);
            AppendArMember(deb, @"data.tar/",
                           TarWithDylib(@"Foo.dylib", '0'), nil);
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(deb, &error) == nil);
        }
        // Symlink/hardlink .dylib entries are refused.
        CHECK(LCUpdaterDebExtractDylibs(
                  DebWithTar(TarWithDylib(@"Foo.dylib", '2')),
                  &error) == nil);
        CHECK(LCUpdaterDebExtractDylibs(
                  DebWithTar(TarWithDylib(@"Foo.dylib", '1')),
                  &error) == nil);
        // Tar completeness: partial trailing header,
        // content after the zero block, and a missing
        // end-of-archive marker are partial extraction,
        // never success with dylibs missing.
        {
            NSMutableData *tar = [NSMutableData data];
            AppendTarEntry(tar, @"Foo.dylib", '0',
                           [@"macho" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            [tar appendBytes:"Bar.dylib" length:9];
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(DebWithTar(tar),
                                            &error) == nil &&
                  error.code == LCUpdaterDebErrorCorruptArchive);
        }
        {
            NSMutableData *tar = [NSMutableData data];
            AppendTarEntry(tar, @"Foo.dylib", '0',
                           [@"macho" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            [tar appendData:[NSMutableData dataWithLength:1024]];
            AppendTarEntry(tar, @"Bar.dylib", '0',
                           [@"macho" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            [tar appendData:[NSMutableData dataWithLength:1024]];
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(DebWithTar(tar),
                                            &error) == nil &&
                  error.code == LCUpdaterDebErrorCorruptArchive);
        }
        {
            NSMutableData *tar = [NSMutableData data];
            AppendTarEntry(tar, @"Foo.dylib", '0',
                           [@"macho" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(DebWithTar(tar),
                                            &error) == nil &&
                  error.code == LCUpdaterDebErrorCorruptArchive);
        }
        // Malformed pax (bad record length, non-numeric
        // size) fails instead of falling back to the
        // truncated header name/size.
        for (NSString *record in @[@"99 path=Foo.dylib\n",
                                   @"12 size=12x\n"]) {
            NSMutableData *tar = [NSMutableData data];
            AppendTarEntry(tar, @"PaxHeaders/Foo", 'x',
                           [record dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            AppendTarEntry(tar, @"Foo.dylib", '0',
                           [@"macho" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            [tar appendData:[NSMutableData dataWithLength:1024]];
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(DebWithTar(tar),
                                            &error) == nil &&
                  error.code == LCUpdaterDebErrorCorruptArchive);
        }
        // Control tar pax path override names the control
        // entry (bsdtar form), like the data tar.
        {
            NSMutableData *deb =
                [NSMutableData dataWithBytes:"!<arch>\n" length:8];
            AppendArMember(deb, @"debian-binary/",
                           [@"2.0\n" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            NSMutableData *controlTar = [NSMutableData data];
            AppendTarEntry(controlTar, @"PaxHeaders/control",
                           'x',
                           [@"18 path=./control\n"
                               dataUsingEncoding:
                                   NSUTF8StringEncoding], nil);
            AppendTarEntry(controlTar, @"./ctl", '0',
                           [@"Package: com.example.foo\n"
                            @"Version: 1.2.3\n"
                            @"Architecture: iphoneos-arm64\n"
                               dataUsingEncoding:
                                   NSUTF8StringEncoding], nil);
            [controlTar appendData:
                [NSMutableData dataWithLength:1024]];
            AppendArMember(deb, @"control.tar/", controlTar, nil);
            AppendArMember(deb, @"data.tar/",
                           TarWithDylib(@"Foo.dylib", '0'), nil);
            CHECK(ExtractsOne(deb, @"Foo.dylib"));
        }
        // Control tar trailing content after the zero
        // block: identity from a spliced archive refused.
        {
            NSMutableData *deb =
                [NSMutableData dataWithBytes:"!<arch>\n" length:8];
            AppendArMember(deb, @"debian-binary/",
                           [@"2.0\n" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            NSMutableData *controlTar = [NSMutableData data];
            AppendTarEntry(controlTar, @"./control", '0',
                           [@"Package: com.example.foo\n"
                            @"Version: 1.2.3\n"
                            @"Architecture: iphoneos-arm64\n"
                               dataUsingEncoding:
                                   NSUTF8StringEncoding], nil);
            [controlTar appendData:
                [NSMutableData dataWithLength:1024]];
            AppendTarEntry(controlTar, @"./extra", '0',
                           [@"junk" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            AppendArMember(deb, @"control.tar/", controlTar, nil);
            AppendArMember(deb, @"data.tar/",
                           TarWithDylib(@"Foo.dylib", '0'), nil);
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(deb, &error) == nil &&
                  error.code == LCUpdaterDebErrorCorruptArchive);
        }
        // Parser differentials (route-A part3 m6): pax
        // duplicate path, GNU longname + pax path, and
        // duplicate longname are refused, not resolved by
        // whichever reader wins.
        {
            // One pax record "<len> key=value\n".
            NSString * (^paxRecord)(NSString *, NSString *) =
                ^NSString *(NSString *key, NSString *value) {
                NSString *body = [NSString stringWithFormat:
                    @" %@=%@\n", key, value];
                NSUInteger length = body.length + 2;
                while ([NSString stringWithFormat:@"%lu%@",
                        (unsigned long)length, body].length !=
                       length) {
                    length++;
                }
                return [NSString stringWithFormat:@"%lu%@",
                        (unsigned long)length, body];
            };
            // Duplicate pax path in one 'x' header.
            NSMutableData *tar = [NSMutableData data];
            NSString *pax = [paxRecord(@"path", @"./Foo.dylib")
                stringByAppendingString:
                    paxRecord(@"path", @"./Bar.dylib")];
            AppendTarEntry(tar, @"pax", 'x',
                           [pax dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            AppendTarEntry(tar, @"./x.dylib", '0',
                           [@"macho" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            [tar appendData:[NSMutableData dataWithLength:1024]];
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(DebWithTar(tar),
                                            &error) == nil);
            // Pax path + GNU longname for the same entry.
            tar = [NSMutableData data];
            AppendTarEntry(tar, @"pax", 'x',
                           [paxRecord(@"path", @"./Foo.dylib")
                               dataUsingEncoding:
                                   NSUTF8StringEncoding], nil);
            AppendTarEntry(tar, @"././@LongLink", 'L',
                           [@"./Bar.dylib" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            AppendTarEntry(tar, @"./x.dylib", '0',
                           [@"macho" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            [tar appendData:[NSMutableData dataWithLength:1024]];
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(DebWithTar(tar),
                                            &error) == nil);
            // Duplicate GNU longname.
            tar = [NSMutableData data];
            AppendTarEntry(tar, @"././@LongLink", 'L',
                           [@"./Foo.dylib" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            AppendTarEntry(tar, @"././@LongLink", 'L',
                           [@"./Bar.dylib" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            AppendTarEntry(tar, @"./x.dylib", '0',
                           [@"macho" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            [tar appendData:[NSMutableData dataWithLength:1024]];
            error = nil;
            CHECK(LCUpdaterDebExtractDylibs(DebWithTar(tar),
                                            &error) == nil);
            // Single pax path still extracts under that name.
            tar = [NSMutableData data];
            AppendTarEntry(tar, @"pax", 'x',
                           [paxRecord(@"path", @"./Foo.dylib")
                               dataUsingEncoding:
                                   NSUTF8StringEncoding], nil);
            AppendTarEntry(tar, @"./x.dylib", '0',
                           [@"macho" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            [tar appendData:[NSMutableData dataWithLength:1024]];
            CHECK(ExtractsOne(DebWithTar(tar), @"Foo.dylib"));
        }
        // Control identity: one paragraph only, canonical
        // field-name case, tightened Version charset.
        {
            NSData * (^debWithControl)(NSString *) =
                ^NSData *(NSString *control) {
                NSMutableData *deb = [NSMutableData
                    dataWithBytes:"!<arch>\n" length:8];
                AppendArMember(deb, @"debian-binary/",
                               [@"2.0\n" dataUsingEncoding:
                                   NSUTF8StringEncoding], nil);
                NSMutableData *controlTar = [NSMutableData data];
                AppendTarEntry(controlTar, @"./control", '0',
                               [control dataUsingEncoding:
                                   NSUTF8StringEncoding], nil);
                [controlTar appendData:
                    [NSMutableData dataWithLength:1024]];
                AppendArMember(deb, @"control.tar/",
                               controlTar, nil);
                AppendArMember(deb, @"data.tar/",
                               TarWithDylib(@"Foo.dylib", '0'),
                               nil);
                return deb;
            };
            // Identity only in the second paragraph: refused.
            error = nil;
            CHECK(LCUpdaterDebReadIdentity(debWithControl(
                @"Description: hi\n"
                @"\n"
                @"Package: com.example.foo\n"
                @"Version: 1.2.3\n"
                @"Architecture: iphoneos-arm64\n"), &error) == nil);
            // Second paragraph cannot shadow the first.
            LCUpdaterDebIdentity *identity =
                LCUpdaterDebReadIdentity(debWithControl(
                    @"Package: com.example.foo\n"
                    @"Version: 1.2.3\n"
                    @"Architecture: iphoneos-arm64\n"
                    @"\n"
                    @"Package: com.example.evil\n"
                    @"Version: 9.9.9\n"
                    @"Architecture: iphoneos-arm64\n"), &error);
            CHECK(identity != nil &&
                  [identity.package isEqualToString:
                      @"com.example.foo"] &&
                  [identity.version isEqualToString:@"1.2.3"]);
            // Case-variant field name: refused.
            error = nil;
            CHECK(LCUpdaterDebReadIdentity(debWithControl(
                @"package: com.example.foo\n"
                @"Version: 1.2.3\n"
                @"Architecture: iphoneos-arm64\n"), &error) == nil);
            error = nil;
            CHECK(LCUpdaterDebReadIdentity(debWithControl(
                @"Package: com.example.foo\n"
                @"package: com.example.evil\n"
                @"Version: 1.2.3\n"
                @"Architecture: iphoneos-arm64\n"), &error) == nil);
            // Bidi/control/unicode version: refused.
            error = nil;
            CHECK(LCUpdaterDebReadIdentity(debWithControl(
                @"Package: com.example.foo\n"
                @"Version: 1.2.3\u202e\n"
                @"Architecture: iphoneos-arm64\n"), &error) == nil);
            error = nil;
            CHECK(LCUpdaterDebReadIdentity(debWithControl(
                @"Package: com.example.foo\n"
                @"Version: 1.2.3;rm\n"
                @"Architecture: iphoneos-arm64\n"), &error) == nil);
            // Epoch with no version behind it: refused.
            error = nil;
            CHECK(LCUpdaterDebReadIdentity(debWithControl(
                @"Package: com.example.foo\n"
                @"Version: 1:\n"
                @"Architecture: iphoneos-arm64\n"), &error) == nil);
            // Epoch/tilde/underscore tweak version: accepted.
            identity = LCUpdaterDebReadIdentity(debWithControl(
                @"Package: com.example.foo\n"
                @"Version: 1:2.0-1~beta_1\n"
                @"Architecture: iphoneos-arm64\n"), &error);
            CHECK(identity != nil &&
                  [identity.version isEqualToString:
                      @"1:2.0-1~beta_1"]);
        }
        // Gunzip ceilings (M8): control tar decompressing
        // past its own cap is refused even though the data
        // cap would allow it; a high-ratio data tar still
        // extracts (preallocation trust is bounded, growth
        // is not).
        {
            NSMutableData *deb =
                [NSMutableData dataWithBytes:"!<arch>\n" length:8];
            AppendArMember(deb, @"debian-binary/",
                           [@"2.0\n" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            NSMutableData *controlTar = [NSMutableData data];
            AppendTarEntry(controlTar, @"./control", '0',
                           [@"Package: com.example.foo\n"
                            @"Version: 1.2.3\n"
                            @"Architecture: iphoneos-arm64\n"
                               dataUsingEncoding:
                                   NSUTF8StringEncoding], nil);
            [controlTar appendData:[NSMutableData
                dataWithLength:17 * 1024 * 1024]];
            AppendArMember(deb, @"control.tar.gz/",
                           GzipMember(controlTar), nil);
            AppendArMember(deb, @"data.tar/",
                           TarWithDylib(@"Foo.dylib", '0'), nil);
            error = nil;
            CHECK(LCUpdaterDebReadIdentity(deb, &error) == nil);
            // High-ratio data tar (~20MB of zero padding).
            NSMutableData *tar = [NSMutableData data];
            AppendTarEntry(tar, @"./Foo.dylib", '0',
                           [@"macho" dataUsingEncoding:
                               NSUTF8StringEncoding], nil);
            [tar appendData:[NSMutableData
                dataWithLength:20 * 1024 * 1024]];
            CHECK(ExtractsOne(DebWithGzip(GzipMember(tar)),
                              @"Foo.dylib"));
        }
        if (failures) { NSLog(@"%d failures", failures); return 1; }
        NSLog(@"Deb tests passed");
    }
    return 0;
}
