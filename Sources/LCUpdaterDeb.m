// LCAppUpdater — minimal .deb extraction (ar + tar / tar.gz), Foundation + zlib.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterDeb.h"
#import "LCUpdaterLocalization.h"
#import <zlib.h>
#import <string.h>
#import <stdlib.h>
#import <limits.h>
#import <sys/stat.h>

NSString * const LCUpdaterDebErrorDomain = @"LCAppUpdater.Deb";
// A01/A09: hard caps so a malicious .deb cannot exhaust memory/disk.
// The whole-file cap (member cap + ar/control slack, matching the
// capped asset download) also bounds callers that read a local
// .deb into memory without a ceiling of their own. Member and
// extracted-dylib bytes are referenced no-copy (below), so peak
// memory is the input plus, for gzip, the decompressed tar —
// not input + member copy + tar + dylib copy (~768 MB at cap).
static const NSUInteger kLCDebMaxMemberBytes = 256 * 1024 * 1024;
static const NSUInteger kLCDebMaxGunzipBytes = 256 * 1024 * 1024;
static const NSUInteger kLCDebMaxDebBytes = 272 * 1024 * 1024;

/// Dedupe key for extracted names: APFS is
/// normalization-insensitive, so NFC/NFD twins are one file.
/// Lowercase alone let the second twin overwrite the first
/// in the extraction folder; compose canonically first.
static NSString *LCDebNameKey(NSString *name) {
    return [[name precomposedStringWithCanonicalMapping]
        lowercaseString] ?: @"";
}

static NSError *LCDebError(LCUpdaterDebError code, NSString *message) {
    // Callers pass the English key; localize here so every .deb error
    // reaches the UI in the UI language, not raw English.
    return [NSError errorWithDomain:LCUpdaterDebErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: LCLocalized(message)}];
}

// ---------------------------------------------------------------------------
// ar
// ---------------------------------------------------------------------------
// ar member header: 60 bytes.
//   name[16] mtime[12] uid[6] gid[6] mode[8] size[10] magic[2] ("`\n")
// Member data follows the header and is padded to an even offset.

static NSString *LCDebTrimField(const uint8_t *bytes, NSUInteger length) {
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < length; i++) {
        char c = (char)bytes[i];
        if (c == ' ' || c == '\0' || c == '\n') {
            break;
        }
        [out appendFormat:@"%c", (unsigned char)c];
    }
    return out;
}

/// Strict ar size field: decimal digits, then space/NUL padding
/// only. Trimming at the first space first would read "12 34"
/// as 12 and desync the member walk from the file; a sign is
/// not part of the format either.
static BOOL LCDebParseArSize(const uint8_t *bytes, NSUInteger length,
                             long long *outSize) {
    long long value = 0;
    BOOL anyDigit = NO;
    BOOL padding = NO;
    for (NSUInteger i = 0; i < length; i++) {
        uint8_t c = bytes[i];
        if (c >= '0' && c <= '9' && !padding) {
            value = value * 10 + (c - '0');
            anyDigit = YES;
        } else if (c == ' ' || c == '\0') {
            padding = YES;
        } else {
            return NO;
        }
    }
    if (!anyDigit) {
        return NO;
    }
    *outSize = value;
    return YES;
}

/// Strict unsigned decimal for "#1/<len>" and "/<offset>" name
/// references: digits only ("12x" is corrupt, not 12).
static BOOL LCDebParseNameNumber(NSString *text, long long *outValue) {
    if (!text.length || text.length > 18) {
        return NO;
    }
    long long value = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < '0' || c > '9') {
            return NO;
        }
        value = value * 10 + (c - '0');
    }
    *outValue = value;
    return YES;
}

static NSData * _Nullable LCDebDataMember(NSData *debData, NSError **error) {
    const uint8_t *bytes = debData.bytes;
    NSUInteger length = debData.length;
    static const char kArMagic[] = "!<arch>\n";
    if (length < 8 || memcmp(bytes, kArMagic, 8) != 0) {
        if (error) {
            *error = LCDebError(LCUpdaterDebErrorNotAnArchive,
                                @"Not a valid .deb file.");
        }
        return nil;
    }
    NSUInteger offset = 8;
    NSData *gnuNameTable = nil;
    while (offset + 60 <= length) {
        const uint8_t *header = bytes + offset;
        if (header[58] != '`' || header[59] != '\n') {
            if (error) {
                *error = LCDebError(LCUpdaterDebErrorCorruptArchive,
                                    @"Corrupt .deb file.");
            }
            return nil;
        }
        NSString *rawName = LCDebTrimField(header, 16);
        // ar member names end with "/": "data.tar.gz/". Strip it (but keep
        // the "//" GNU string-table member intact).
        if (![rawName isEqualToString:@"//"] && [rawName hasSuffix:@"/"]) {
            rawName = [rawName substringToIndex:rawName.length - 1];
        }
        long long size = 0;
        if (!LCDebParseArSize(header + 48, 10, &size) ||
            (NSUInteger)size > kLCDebMaxMemberBytes || offset + 60 + (NSUInteger)size > length) {
            if (error) {
                *error = LCDebError(LCUpdaterDebErrorCorruptArchive,
                                    @"Corrupt .deb file.");
            }
            return nil;
        }
        NSUInteger dataOffset = offset + 60;
        // BSD long name: "#1/<len>" — the name is the first <len> data bytes.
        NSString *name = rawName;
        NSUInteger nameLength = 0;
        if ([rawName hasPrefix:@"#1/"]) {
            long long parsedNameLength = 0;
            if (!LCDebParseNameNumber([rawName substringFromIndex:3],
                                      &parsedNameLength) ||
                parsedNameLength <= 0 ||
                parsedNameLength > size) {
                // A name length outside the member is corrupt,
                // not a member to skip under its raw "#1/" name.
                if (error) {
                    *error = LCDebError(LCUpdaterDebErrorCorruptArchive,
                                        @"Corrupt .deb file.");
                }
                return nil;
            }
            nameLength = (NSUInteger)parsedNameLength;
            name = [[NSString alloc] initWithBytes:bytes + dataOffset
                                              length:nameLength
                                            encoding:NSUTF8StringEncoding] ?: rawName;
            dataOffset += nameLength;
        } else if ([rawName hasPrefix:@"/"] && rawName.length > 1) {
            // GNU long name: "/<offset>" into the "//" string
            // table. A non-numeric suffix ("/SYM64" symbol
            // table) is an ordinary member to skip, never
            // offset 0 of the table. A numeric reference
            // without a table, or past its end, is corrupt —
            // silently skipping it could skip the data member
            // under a name nobody verified.
            long long parsedOffset = 0;
            if (LCDebParseNameNumber([rawName substringFromIndex:1],
                                     &parsedOffset)) {
                if (!gnuNameTable ||
                    (NSUInteger)parsedOffset >= gnuNameTable.length) {
                    if (error) {
                        *error = LCDebError(LCUpdaterDebErrorCorruptArchive,
                                            @"Corrupt .deb file.");
                    }
                    return nil;
                }
                NSUInteger tableOffset = (NSUInteger)parsedOffset;
                const uint8_t *table = gnuNameTable.bytes;
                NSUInteger end = tableOffset;
                // Entries end "/\n"; a '/' inside the name is
                // part of it, so only stop at the terminator.
                while (end < gnuNameTable.length && table[end] != '\n' &&
                       !(table[end] == '/' &&
                         end + 1 < gnuNameTable.length &&
                         table[end + 1] == '\n')) {
                    end++;
                }
                name = [[NSString alloc] initWithBytes:table + tableOffset
                                                  length:end - tableOffset
                                                encoding:NSUTF8StringEncoding] ?: rawName;
            }
        }
        if (![name isEqualToString:@"//"] &&
            [name hasSuffix:@"/"]) {
            name = [name substringToIndex:name.length - 1];
        }
        // No-copy: the member is a slice of debData, which the
        // caller keeps alive for the whole extraction (see
        // LCUpdaterDebExtractDylibs). Copying it doubled the
        // peak for a plain-tar .deb.
        NSData *memberData = [[NSData alloc]
            initWithBytesNoCopy:(void *)(bytes + dataOffset)
                         length:(NSUInteger)size - (dataOffset - (offset + 60))
                   freeWhenDone:NO];
        if ([name isEqualToString:@"//"]) {
            gnuNameTable = memberData;
        } else if ([name isEqualToString:@"data.tar.gz"] || [name isEqualToString:@"data.tar"]) {
            return memberData;
        } else if ([name hasPrefix:@"data.tar."]) {
            if (error) {
                *error = LCDebError(LCUpdaterDebErrorUnsupportedCompression,
                                    @"This .deb uses an unsupported data compression (only data.tar.gz and data.tar are supported).");
            }
            return nil;
        }
        offset = offset + 60 + (NSUInteger)size;
        if (offset % 2 != 0) {
            offset += 1;
        }
    }
    if (error) {
        *error = LCDebError(LCUpdaterDebErrorNoDataMember,
                            @"The .deb file is missing its data archive.");
    }
    return nil;
}

// ---------------------------------------------------------------------------
// gzip
// ---------------------------------------------------------------------------

static NSData * _Nullable LCDebGunzip(NSData *data, NSError **error) {
    z_stream stream;
    memset(&stream, 0, sizeof(stream));
    stream.next_in = (Bytef *)data.bytes;
    stream.avail_in = (uInt)data.length;
    // 15 + 16: gzip wrapper.
    if (inflateInit2(&stream, 15 + 16) != Z_OK) {
        if (error) {
            *error = LCDebError(LCUpdaterDebErrorCorruptArchive,
                                @"Could not decompress the .deb data.");
        }
        return nil;
    }
    // Cap the preallocation: member cap is 256 MB, 3x would try
    // to reserve 768 MB up front. Grow by chunks instead.
    NSMutableData *out = [NSMutableData
        dataWithCapacity:MIN(data.length * 3, (NSUInteger)1024 * 1024)];
    uint8_t buffer[32768];
    int result;
    // Multi-member gzip: concatenated members are one logical
    // stream (split tar payloads, pigz-style writers). Stopping
    // at the first member's end silently dropped every later
    // member — a truncated tar that still extracted, or hid
    // entries past the split. After each member, reset and
    // continue while input remains; trailing garbage then
    // fails inflate instead of being ignored. Member count is
    // capped so millions of empty members cannot burn CPU.
    NSUInteger members = 1;
    do {
        stream.next_out = buffer;
        stream.avail_out = sizeof(buffer);
        result = inflate(&stream, Z_NO_FLUSH);
        if (result == Z_BUF_ERROR) {
            // No progress is possible (truncated stream with no more
            // input): accepting this status would loop forever.
            inflateEnd(&stream);
            if (error) {
                *error = LCDebError(LCUpdaterDebErrorCorruptArchive,
                                    @"Could not decompress the .deb data.");
            }
            return nil;
        }
        if (result != Z_OK && result != Z_STREAM_END) {
            inflateEnd(&stream);
            if (error) {
                *error = LCDebError(LCUpdaterDebErrorCorruptArchive,
                                    @"Could not decompress the .deb data.");
            }
            return nil;
        }
        NSUInteger produced = sizeof(buffer) - stream.avail_out;
        if (out.length + produced > kLCDebMaxGunzipBytes) {
            inflateEnd(&stream);
            if (error) { *error = LCDebError(LCUpdaterDebErrorCorruptArchive, @"Could not decompress the .deb data."); }
            return nil;
        }
        if (produced > 0) {
            [out appendBytes:buffer length:produced];
        }
        if (result == Z_STREAM_END && stream.avail_in > 0) {
            if (++members > 4096 ||
                inflateReset(&stream) != Z_OK) {
                inflateEnd(&stream);
                if (error) {
                    *error = LCDebError(
                        LCUpdaterDebErrorCorruptArchive,
                        @"Could not decompress the .deb data.");
                }
                return nil;
            }
            result = Z_OK; // another member follows
        }
    } while (result != Z_STREAM_END);
    inflateEnd(&stream);
    return out;
}

// ---------------------------------------------------------------------------
// tar
// ---------------------------------------------------------------------------
// 512-byte headers. name[0..99], size octal at [124..135], typeflag at [156],
// ustar prefix at [345..499]. GNU longname entries (type 'L') carry the next
// entry's full name in their data.

static long long LCDebOctal(const uint8_t *bytes, NSUInteger length) {
    // Octal digits with space/NUL padding on either side, but
    // padding between digits ("1 2") is corrupt, not 10: the
    // walk must not land somewhere the writer never pointed.
    long long value = 0;
    BOOL anyDigit = NO;
    BOOL trailingPadding = NO;
    for (NSUInteger i = 0; i < length; i++) {
        uint8_t c = bytes[i];
        if (c == '\0' || c == ' ') {
            if (anyDigit) {
                trailingPadding = YES;
            }
            continue;
        }
        if (c < '0' || c > '7' || trailingPadding) {
            return -1;
        }
        value = value * 8 + (c - '0');
        anyDigit = YES;
    }
    return anyDigit ? value : -1;
}

/// NUL-terminated header field (name/prefix): read to the first
/// NUL, not the whole field — trimming NULs off both ends left
/// interior NULs in a name shorter than its field. Non-UTF-8
/// bytes fall back to Latin-1 so the ".dylib" suffix still
/// matches instead of the entry silently vanishing.
static NSString *LCDebTarField(const uint8_t *bytes, NSUInteger length) {
    NSUInteger end = 0;
    while (end < length && bytes[end] != 0) {
        end++;
    }
    return [[NSString alloc] initWithBytes:bytes
                                    length:end
                                  encoding:NSUTF8StringEncoding] ?:
        [[NSString alloc] initWithBytes:bytes
                                 length:end
                               encoding:NSISOLatin1StringEncoding] ?:
        @"";
}

/// Parse a pax extended header ('x') for the two overrides that
/// change how the NEXT entry is read: path (long name the ustar
/// header only truncates) and size (the header size field is a
/// placeholder). Records are "<len> <key>=<value>\n" with len
/// covering the whole record. Unknown keys (atime, SCHILY.*…)
/// are ignored; a malformed record stops the parse and keeps
/// whatever was already read, matching the old skip-the-header
/// behavior instead of rejecting a readable .deb.
static void LCDebParsePax(const uint8_t *bytes, NSUInteger length,
                          NSString **outName, long long *outSize) {
    NSUInteger offset = 0;
    while (offset < length) {
        NSUInteger space = offset;
        while (space < length && bytes[space] != ' ' &&
               space - offset < 20) {
            space++;
        }
        if (space >= length || bytes[space] != ' ' ||
            space == offset || space - offset > 10) {
            return;
        }
        long long recordLength = 0;
        for (NSUInteger i = offset; i < space; i++) {
            if (bytes[i] < '0' || bytes[i] > '9') {
                return;
            }
            recordLength = recordLength * 10 + (bytes[i] - '0');
        }
        if (recordLength < (long long)(space - offset + 2) ||
            offset + (NSUInteger)recordLength > length ||
            bytes[offset + (NSUInteger)recordLength - 1] != '\n') {
            return;
        }
        NSUInteger recordEnd = offset + (NSUInteger)recordLength - 1;
        NSUInteger equals = space + 1;
        while (equals < recordEnd && bytes[equals] != '=') {
            equals++;
        }
        if (equals < recordEnd) {
            NSString *key = LCDebTarField(bytes + space + 1,
                                          equals - space - 1);
            NSUInteger valueLength = recordEnd - equals - 1;
            if ([key isEqualToString:@"path"] &&
                valueLength > 0 && valueLength <= 4096) {
                *outName = LCDebTarField(bytes + equals + 1,
                                         valueLength);
            } else if ([key isEqualToString:@"size"] &&
                       valueLength > 0 && valueLength <= 19) {
                long long value = 0;
                BOOL valid = YES;
                for (NSUInteger i = 0; i < valueLength; i++) {
                    uint8_t c = bytes[equals + 1 + i];
                    if (c < '0' || c > '9' ||
                        value > (LLONG_MAX - (c - '0')) / 10) {
                        valid = NO;
                        break;
                    }
                    value = value * 10 + (c - '0');
                }
                if (valid) {
                    *outSize = value;
                }
            }
        }
        offset += (NSUInteger)recordLength;
    }
}

static NSArray<NSString *> * _Nullable LCDebExtractTar(NSData *tarData,
                                                         NSString *directory,
                                                         NSError **error) {
    const uint8_t *bytes = tarData.bytes;
    NSUInteger length = tarData.length;
    NSMutableArray<NSString *> *extracted = [NSMutableArray array];
    NSMutableSet<NSString *> *usedNames = [NSMutableSet set];
    NSUInteger offset = 0;
    NSString *pendingLongName = nil;
    NSString *pendingPaxName = nil;
    long long pendingPaxSize = -1;
    while (offset + 512 <= length) {
        const uint8_t *header = bytes + offset;
        BOOL allZero = YES;
        for (NSUInteger i = 0; i < 512; i++) {
            if (header[i] != 0) {
                allZero = NO;
                break;
            }
        }
        if (allZero) {
            break; // End of archive (two zero blocks).
        }
        long long size = LCDebOctal(header + 124, 12);
        if (size < 0) {
            if (error) {
                *error = LCDebError(LCUpdaterDebErrorCorruptArchive,
                                    @"Corrupt .deb file.");
            }
            return nil;
        }
        char typeflag = (char)header[156];
        // A pax header describes the next file entry, not the
        // next header of any kind: keep it pending across
        // 'x'/'g'/'L'/'K' metadata entries.
        NSString *paxName = nil;
        if (typeflag != 'x' && typeflag != 'g' &&
            typeflag != 'L' && typeflag != 'K') {
            paxName = pendingPaxName;
            if (pendingPaxSize >= 0) {
                size = pendingPaxSize;
            }
            pendingPaxName = nil;
            pendingPaxSize = -1;
        }
        NSUInteger dataOffset = offset + 512;
        if (size < 0 || (NSUInteger)size > length ||
            dataOffset + (NSUInteger)size > length) {
            if (error) {
                *error = LCDebError(LCUpdaterDebErrorCorruptArchive,
                                    @"Corrupt .deb file.");
            }
            return nil;
        }
        NSString *name = nil;
        if (pendingLongName.length && typeflag != 'x' &&
            typeflag != 'g' && typeflag != 'L' &&
            typeflag != 'K') {
            name = pendingLongName;
            pendingLongName = nil;
        } else if (paxName.length) {
            name = paxName;
        } else {
            NSString *shortName = LCDebTarField(header, 100);
            BOOL isUstar = (memcmp(header + 257, "ustar", 5) == 0);
            if (isUstar && header[345] != 0) {
                NSString *prefix = LCDebTarField(header + 345, 155);
                if (prefix.length) {
                    name = [prefix stringByAppendingFormat:@"/%@", shortName];
                } else {
                    name = shortName;
                }
            } else {
                name = shortName;
            }
        }
        if (typeflag == 'x') {
            // Pax extended header: path/size overrides for the
            // next entry (bsdtar writes these for long names;
            // skipping them lost the .dylib suffix or desynced
            // the walk on a placeholder header size).
            LCDebParsePax(bytes + dataOffset, (NSUInteger)size,
                          &pendingPaxName, &pendingPaxSize);
        } else if (typeflag == 'L') {
            if (size > 4096) {
                if (error) { *error = LCDebError(LCUpdaterDebErrorCorruptArchive, @"Corrupt .deb file."); }
                return nil;
            }
            // GNU longname: the data is the next entry's full name.
            pendingLongName = LCDebTarField(bytes + dataOffset,
                                            (NSUInteger)size);
        } else if (typeflag == '0' || typeflag == '\0' ||
                   typeflag == '7') {
            // '7' is a contiguous regular file. A trailing
            // slash on a regular entry is writer noise.
            while ([name hasSuffix:@"/"]) {
                name = [name substringToIndex:name.length - 1];
            }
            if ([name.lowercaseString hasSuffix:@".dylib"] &&
                name.lastPathComponent.length > @".dylib".length) {
                if (extracted.count >= 64) {
                    if (error) { *error = LCDebError(LCUpdaterDebErrorCorruptArchive, @"Corrupt .deb file."); }
                    return nil;
                }
                NSString *base = [name lastPathComponent];
                NSString *candidate = base;
                NSUInteger suffix = 2;
                while ([usedNames containsObject:LCDebNameKey(candidate)]) {
                    candidate = [[base stringByDeletingPathExtension]
                        stringByAppendingFormat:@"-%lu.%@", (unsigned long)suffix,
                        [base pathExtension]];
                    suffix++;
                }
                [usedNames addObject:LCDebNameKey(candidate)];
                NSString *destination = [directory stringByAppendingPathComponent:candidate];
                // A03: containment re-check after standardization.
                NSString *stdDir = [directory stringByStandardizingPath];
                NSString *stdDest = [destination stringByStandardizingPath];
                if (![stdDest hasPrefix:[stdDir stringByAppendingString:@"/"]]) {
                    if (error) { *error = LCDebError(LCUpdaterDebErrorCorruptArchive, @"Corrupt .deb file."); }
                    return nil;
                }
                // No-copy slice of tarData (retained by the
                // caller for the whole extraction); the atomic
                // write below is synchronous.
                NSData *content = [[NSData alloc]
                    initWithBytesNoCopy:(void *)(bytes + dataOffset)
                                 length:(NSUInteger)size
                           freeWhenDone:NO];
                // A05: known-insufficient free space fails before
                // the atomic write (unknown free space proceeds).
                NSDictionary *fsAttrs = [[NSFileManager defaultManager]
                    attributesOfFileSystemForPath:directory error:nil];
                id freeSize = fsAttrs[NSFileSystemFreeSize];
                if ([freeSize isKindOfClass:[NSNumber class]] &&
                    [(NSNumber *)freeSize longLongValue] <
                        (int64_t)content.length) {
                    if (error) {
                        *error = LCDebError(
                            LCUpdaterDebErrorCorruptArchive,
                            @"Not enough free space to install this update.");
                    }
                    return nil;
                }
                NSError *writeError = nil;
                if (![content writeToFile:destination options:NSDataWritingAtomic error:&writeError]) {
                    if (error) {
                        *error = writeError ?: LCDebError(LCUpdaterDebErrorCorruptArchive,
                                                          @"Could not extract a .dylib from the .deb file.");
                    }
                    return nil;
                }
                chmod(destination.fileSystemRepresentation, 0755);
                [extracted addObject:destination];
            }
        }
        // 'x'/'g' extended headers and everything else: skip the data.
        offset = dataOffset + (NSUInteger)size;
        if (offset % 512 != 0) {
            offset += 512 - (offset % 512);
        }
    }
    [extracted sortUsingSelector:@selector(compare:)];
    return extracted;
}

NSArray<NSString *> * _Nullable LCUpdaterDebExtractDylibs(NSData *debData,
                                                            NSError **error) {
    if (![debData isKindOfClass:[NSData class]] ||
        debData.length > kLCDebMaxDebBytes) {
        if (error) {
            *error = LCDebError(LCUpdaterDebErrorCorruptArchive,
                                @"Corrupt .deb file.");
        }
        return nil;
    }
    // tarData (and, for plain tar, every extracted slice) is a
    // no-copy view into debData: keep it alive past extraction.
    NSData *keepAlive = debData;
    NSError *dataError = nil;
    NSData *tarData = LCDebDataMember(debData, &dataError);
    if (!tarData) {
        if (error) {
            *error = dataError ?: LCDebError(LCUpdaterDebErrorNoDataMember,
                                             @"The .deb file is missing its data archive.");
        }
        return nil;
    }
    // The member name check in LCDebDataMember already rejected .xz/.zst, but
    // a gzip member is only recognizable by its magic bytes.
    NSData *tar = tarData;
    if (tarData.length >= 2 && ((const uint8_t *)tarData.bytes)[0] == 0x1f &&
        ((const uint8_t *)tarData.bytes)[1] == 0x8b) {
        NSError *gunzipError = nil;
        tar = LCDebGunzip(tarData, &gunzipError);
        if (!tar) {
            if (error) {
                *error = gunzipError;
            }
            return nil;
        }
    }
    NSString *directory = [NSTemporaryDirectory()
        stringByAppendingPathComponent:
            [NSString stringWithFormat:@"LCAppUpdaterDeb-%@", NSUUID.UUID.UUIDString]];
    NSError *dirError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:directory
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&dirError]) {
        if (error) {
            *error = dirError ?: LCDebError(LCUpdaterDebErrorCorruptArchive,
                                            @"Could not create a temporary extraction folder.");
        }
        return nil;
    }
    NSError *tarError = nil;
    NSArray<NSString *> *extracted = LCDebExtractTar(tar, directory, &tarError);
    (void)keepAlive.length;
    if (!extracted) {
        [[NSFileManager defaultManager] removeItemAtPath:directory error:nil];
        if (error) {
            *error = tarError;
        }
        return nil;
    }
    if (extracted.count == 0) {
        [[NSFileManager defaultManager] removeItemAtPath:directory error:nil];
        if (error) {
            *error = LCDebError(LCUpdaterDebErrorNoDylib,
                                @"The .deb file contains no .dylib to install.");
        }
        return nil;
    }
    return extracted;
}
