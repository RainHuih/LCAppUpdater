#import "LCUpdaterIPAInfo.h"
#import "LCUpdaterVersionOrder.h"
#import <zlib.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

@implementation LCUpdaterIPAInfo
@end
static NSString *LCSanitized(NSString *v){
 if(![v isKindOfClass:[NSString class]]) return nil;
 if(v.length>256) v=[v substringToIndex:256];
 NSMutableString *o=[NSMutableString stringWithCapacity:v.length];
 for(NSUInteger i=0;i<v.length;i++){unichar c=[v characterAtIndex:i];
  if(c<0x20||c==0x7f||(c>=0x202a&&c<=0x202e)||(c>=0x2066&&c<=0x2069)) continue;
  // Lone surrogates (incl. a pair split by the 256 cut)
  // are dropped; a valid pair is kept whole.
  if(c>=0xd800&&c<=0xdbff){
   if(i+1<v.length){unichar d=[v characterAtIndex:i+1];
    if(d>=0xdc00&&d<=0xdfff){[o appendFormat:@"%C%C",c,d];i++;}}
   continue;}
  if(c>=0xdc00&&c<=0xdfff) continue;
  [o appendFormat:@"%C",c];}
 return o.length?o:nil;
}

static uint16_t LE16(const uint8_t *p){return p[0]|(p[1]<<8);}
static uint32_t LE32(const uint8_t *p){return p[0]|(p[1]<<8)|(p[2]<<16)|((uint32_t)p[3]<<24);}

LCUpdaterIPAInfo *LCUpdaterReadIPAInfo(NSString *path) {
    if (!path.length) return nil;
    // O_NOFOLLOW, matching the structural check and the
    // content hash: following a swapped-in symlink leaf
    // read another package's identity for these bytes.
    int fd = open(path.fileSystemRepresentation,
                  O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat info;
    memset(&info, 0, sizeof(info));
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode)) {
        close(fd);
        return nil;
    }
    NSFileHandle *fh = [[NSFileHandle alloc]
        initWithFileDescriptor:fd closeOnDealloc:YES];
    if (!fh) {
        close(fd);
        return nil;
    }
    @try {
        unsigned long long fileSize = [fh seekToEndOfFile];
        if (fileSize < 22 || fileSize > (unsigned long long)4*1024*1024*1024ULL) return nil;
        // End of central directory: search last 64KB+22.
        unsigned long long tailLen = MIN(fileSize, 65557ULL);
        [fh seekToFileOffset:fileSize - tailLen];
        NSData *tail = [fh readDataOfLength:(NSUInteger)tailLen];
        const uint8_t *tb = tail.bytes;
        NSInteger eocd = -1;
        for (NSInteger i = (NSInteger)tail.length - 22; i >= 0; i--) {
            if (LE32(tb+i) == 0x06054b50 && i + 22 + LE16(tb+i+20) == (NSInteger)tail.length) { eocd = i; break; }
        }
        if (eocd < 0) return nil;
        // Single-disk archive only, entry count must be
        // representable (0xFFFF is the zip64 sentinel).
        if (LE16(tb+eocd+4) != 0 || LE16(tb+eocd+6) != 0 ||
            LE16(tb+eocd+8) != LE16(tb+eocd+10) ||
            LE16(tb+eocd+10) == 0xFFFF) return nil;
        uint32_t cdSize = LE32(tb+eocd+12);
        uint32_t cdOffset = LE32(tb+eocd+16);
        if (cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF) return nil; // zip64 unsupported
        if ((unsigned long long)cdOffset + cdSize != fileSize - tailLen + (unsigned long long)eocd || cdSize > 16*1024*1024) return nil;
        [fh seekToFileOffset:cdOffset];
        NSData *cd = [fh readDataOfLength:cdSize];
        const uint8_t *p = cd.bytes; NSUInteger remaining = cd.length;
        NSString *bestName = nil; uint32_t bestLocal = 0, bestComp = 0, bestUncomp = 0, bestCRC = 0; uint16_t bestMethod = 0;
        NSUInteger entriesSeen = 0;
        while (remaining >= 46) {
            if (LE32(p) != 0x02014b50) return nil; // malformed CD
            entriesSeen++;
            uint16_t flags = LE16(p+8);
            uint16_t method = LE16(p+10);
            uint32_t comp = LE32(p+20), uncomp = LE32(p+24);
            uint16_t nameLen = LE16(p+28), extraLen = LE16(p+30), commentLen = LE16(p+32);
            uint32_t local = LE32(p+42);
            NSUInteger entryLen = 46 + nameLen + extraLen + commentLen;
            if (entryLen > remaining) break;
            // Byte-check Payload/<App>.app/Info.plist before allocating.
            const uint8_t *nb = p + 46;
            BOOL match = nameLen > 21 && memcmp(nb, "Payload/", 8) == 0 &&
                memcmp(nb + nameLen - 11, "/Info.plist", 11) == 0 &&
                memchr(nb + 8, '/', nameLen - 18) == nb + nameLen - 11 &&
                nameLen >= 15 && memcmp(nb + nameLen - 15, ".app", 4) == 0;
            if (match) {
                if (bestName) return nil; // duplicate app plist: ambiguous
                if (flags & 0x41) return nil; // encrypted entry
                if (!(uncomp > 0 && uncomp <= 4*1024*1024 && comp <= 4*1024*1024)) return nil;
                if (method == 0 && comp != uncomp) return nil;
                bestCRC = LE32(p+16);
                bestName = [[NSString alloc] initWithBytes:nb length:nameLen encoding:NSUTF8StringEncoding];
                if (!bestName) return nil;
                bestLocal = local; bestComp = comp; bestUncomp = uncomp; bestMethod = method;
            }
            p += entryLen; remaining -= entryLen;
        }
        // CD must be consumed exactly, with the declared
        // entry count: trailing garbage or a truncated
        // directory is malformed, not a partial listing.
        if (remaining != 0 ||
            entriesSeen != LE16(tb+eocd+10)) return nil;
        if (!bestName) return nil;
        [fh seekToFileOffset:bestLocal];
        NSData *lh = [fh readDataOfLength:30];
        if (lh.length < 30 || LE32(lh.bytes) != 0x04034b50) return nil;
        const uint8_t *lb = lh.bytes;
        uint16_t ln = LE16(lb+26), le = LE16(lb+28);
        if (LE16(lb+8) != bestMethod) return nil;
        if (LE16(lb+6) & 0x41) return nil; // encrypted
        uint32_t lcrc = LE32(lb+14);
        if (lcrc && lcrc != bestCRC) return nil;
        uint32_t lcomp = LE32(lb+18), luncomp = LE32(lb+22);
        if ((lcomp && lcomp != bestComp) || (luncomp && luncomp != bestUncomp)) return nil;
        unsigned long long dataOff = (unsigned long long)bestLocal + 30 + ln + le;
        if (dataOff + bestComp > fileSize) return nil;
        [fh seekToFileOffset:bestLocal + 30];
        NSData *lname = [fh readDataOfLength:ln];
        if (![lname isEqualToData:[bestName dataUsingEncoding:NSUTF8StringEncoding]]) return nil;
        [fh seekToFileOffset:dataOff];
        NSData *compData = [fh readDataOfLength:bestComp];
        if (compData.length != bestComp) return nil;
        NSData *plistData = nil;
        if (bestMethod == 0) {
            plistData = compData;
        } else if (bestMethod == 8) {
            NSMutableData *out = [NSMutableData dataWithLength:bestUncomp];
            z_stream zs = {0};
            zs.next_in = (Bytef *)compData.bytes; zs.avail_in = (uInt)compData.length;
            zs.next_out = out.mutableBytes; zs.avail_out = (uInt)out.length;
            if (inflateInit2(&zs, -15) != Z_OK) return nil;
            int rc = inflate(&zs, Z_FINISH);
            uInt availIn = zs.avail_in;
            inflateEnd(&zs);
            // Z_OK here means the stream did not end: a
            // truncated deflate that happened to fill the
            // output buffer is not the declared entry.
            // Trailing bytes after the stream end are
            // likewise not part of the entry.
            if (rc != Z_STREAM_END || zs.total_out != bestUncomp ||
                availIn != 0) return nil;
            plistData = out;
        } else return nil;
        if (plistData.length != bestUncomp) return nil;
        if ((uint32_t)crc32(crc32(0L, Z_NULL, 0),
                            plistData.bytes,
                            (uInt)plistData.length) != bestCRC)
            return nil;
        id plist = [NSPropertyListSerialization propertyListWithData:plistData options:0 format:NULL error:nil];
        if (![plist isKindOfClass:[NSDictionary class]]) return nil;
        NSDictionary *d = plist;
        LCUpdaterIPAInfo *info = [[LCUpdaterIPAInfo alloc] init];
        info.fileSize = (int64_t)fileSize;
        info.bundleIdentifier = LCSanitized(d[@"CFBundleIdentifier"]);
        info.version = LCSanitized(d[@"CFBundleShortVersionString"]);
        info.buildVersion = LCSanitized(d[@"CFBundleVersion"]);
        info.displayName = LCSanitized(d[@"CFBundleDisplayName"]);
        if (!info.displayName) info.displayName = LCSanitized(d[@"CFBundleName"]);
        info.minimumOSVersion = LCSanitized(d[@"MinimumOSVersion"]);
        if (!info.version.length) info.version = info.buildVersion;
        return info.bundleIdentifier.length || info.version.length ? info : nil;
    } @catch (__unused NSException *e) {
        return nil;
    } @finally {
        [fh closeFile];
    }
}


static NSString *LCTrimmedOrNil(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

BOOL LCUpdaterDeclaredSizeMismatch(NSNumber *declaredSize,
                                   int64_t actualSize) {
    if (![declaredSize isKindOfClass:[NSNumber class]] ||
        actualSize <= 0) {
        return NO;
    }
    double declared = declaredSize.doubleValue;
    if (!(declared > 0) || declared >= 9223372036854775808.0 ||
        declared != floor(declared)) {
        return NO; // invalid declaration is advisory noise
    }
    return (int64_t)declared != actualSize;
}

/// Split a "1.2.3 (45)" / "v1.2.3" spelling into clean version
/// plus the parenthesized build, when present.
static void LCSplitVersionBuild(NSString *value,
                                NSString **outClean,
                                NSString **outBuild) {
    NSString *clean = LCTrimmedOrNil(value);
    NSString *suffixBuild = nil;
    if ([clean hasSuffix:@")"]) {
        NSRange open = [clean rangeOfString:@" ("
                                    options:NSBackwardsSearch];
        if (open.location != NSNotFound && open.location > 0) {
            NSString *inner = [clean substringWithRange:
                NSMakeRange(open.location + 2,
                            clean.length - open.location - 3)];
            if (inner.length &&
                [inner rangeOfCharacterFromSet:
                    [NSCharacterSet characterSetWithCharactersInString:
                        @"() \t"]].location == NSNotFound) {
                suffixBuild = inner;
                clean = [clean substringToIndex:open.location];
            }
        }
    }
    if (([clean hasPrefix:@"v"] || [clean hasPrefix:@"V"]) &&
        clean.length > 1) {
        unichar next = [clean characterAtIndex:1];
        if (next >= '0' && next <= '9') {
            clean = [clean substringFromIndex:1];
        }
    }
    if (outClean) { *outClean = clean; }
    if (outBuild) { *outBuild = suffixBuild; }
}

/// Verdict for a declared-vs-actual version/build mismatch:
/// warn-and-allow, except a strict install whose actual
/// direction against the installed version inverts the
/// declared direction. A rollback to an older actual and an
/// update to a newer actual under a mismatched tag both warn;
/// an "update" that actually downgrades and a "rollback" that
/// actually upgrades block. Unknown/incomparable installed
/// versions cannot prove inversion and only warn.
static LCUpdaterIPAIdentityVerdict LCVersionMismatchVerdict(
    BOOL strictVersion,
    NSString *declaredClean, NSString *wantedBuild,
    NSString *actualVersion, NSString *actualBuild,
    NSString *installedVersion, NSString *installedBuild) {
    if (!strictVersion) {
        return LCUpdaterIPAIdentityWarning;
    }
    NSString *installedClean = nil;
    NSString *installedSuffixBuild = nil;
    LCSplitVersionBuild(installedVersion, &installedClean,
                        &installedSuffixBuild);
    NSString *installedWantedBuild =
        LCTrimmedOrNil(installedBuild) ?: installedSuffixBuild;
    if (!installedClean.length ||
        !LCUpdaterVersionsAreComparable(declaredClean,
                                        installedClean) ||
        !LCUpdaterVersionsAreComparable(actualVersion,
                                        installedClean)) {
        return LCUpdaterIPAIdentityWarning;
    }
    // An IPA without a short version reports its build as the
    // version ("45" against an installed "2.0"): a bare
    // single-component actual/declared against a dotted
    // installed version is not a trustworthy direction.
    if ([installedClean containsString:@"."] &&
        (![declaredClean containsString:@"."] ||
         ![actualVersion containsString:@"."])) {
        return LCUpdaterIPAIdentityWarning;
    }
    NSComparisonResult declaredVsInstalled =
        LCUpdaterVersionCompare(declaredClean, wantedBuild,
                                installedClean,
                                installedWantedBuild);
    NSComparisonResult actualVsInstalled =
        LCUpdaterVersionCompare(actualVersion, actualBuild,
                                installedClean,
                                installedWantedBuild);
    BOOL inverted =
        (declaredVsInstalled == NSOrderedDescending &&
         actualVsInstalled == NSOrderedAscending) ||
        (declaredVsInstalled == NSOrderedAscending &&
         actualVsInstalled == NSOrderedDescending);
    return inverted ? LCUpdaterIPAIdentityBlocked
                    : LCUpdaterIPAIdentityWarning;
}

LCUpdaterIPAIdentityVerdict LCUpdaterIPAIdentityCheckWithInstalled(
    LCUpdaterIPAInfo *info,
    NSString *expectedBundleIdentifier,
    NSString *declaredVersion,
    NSString *declaredBuild,
    BOOL strictVersion,
    NSString *installedVersion,
    NSString *installedBuild) {
    NSString *expectedBundle = LCTrimmedOrNil(expectedBundleIdentifier);
    NSString *declaredClean = nil;
    NSString *suffixBuild = nil;
    LCSplitVersionBuild(declaredVersion, &declaredClean,
                        &suffixBuild);
    NSString *wantedBuild = LCTrimmedOrNil(declaredBuild) ?: suffixBuild;

    if (!info) {
        return strictVersion ? LCUpdaterIPAIdentityBlocked
                             : LCUpdaterIPAIdentityWarning;
    }
    NSString *actualBundle = LCTrimmedOrNil(info.bundleIdentifier);
    if (expectedBundle.length) {
        if (!actualBundle.length) {
            return strictVersion ? LCUpdaterIPAIdentityBlocked
                                 : LCUpdaterIPAIdentityWarning;
        }
        if ([actualBundle caseInsensitiveCompare:expectedBundle] !=
            NSOrderedSame) {
            // Ordinary install: warn-and-allow via the confirm
            // card, which shows the actual bundle ID. Encrypted
            // sources declare synthetic bundle IDs, so a mismatch
            // alone must not block, delete, or fall back. Strict
            // (rollback/backup-guarded) still blocks: installing
            // a different app defeats the rollback itself.
            return strictVersion ? LCUpdaterIPAIdentityBlocked
                                 : LCUpdaterIPAIdentityWarning;
        }
    }
    NSString *actualVersion = LCTrimmedOrNil(info.version);
    NSString *actualBuild = LCTrimmedOrNil(info.buildVersion);
    if (declaredClean.length) {
        if (!actualVersion.length) {
            // No actual version to verify or warn about: strict
            // installs fail closed, ordinary installs warn.
            return strictVersion ? LCUpdaterIPAIdentityBlocked
                                 : LCUpdaterIPAIdentityWarning;
        }
        BOOL versionMatches =
            [actualVersion caseInsensitiveCompare:declaredClean] ==
                NSOrderedSame ||
            // Some listings declare the build as the version.
            (actualBuild.length &&
             [actualBuild caseInsensitiveCompare:declaredClean] ==
                 NSOrderedSame && !wantedBuild.length);
        if (!versionMatches) {
            // Tag != actual only warns, even with a backup or
            // on rollback: the confirm card shows the actual
            // version and the backup still guards the installed
            // app. Only a direction inversion blocks (strict).
            return LCVersionMismatchVerdict(
                strictVersion, declaredClean, wantedBuild,
                actualVersion, actualBuild,
                installedVersion, installedBuild);
        }
        if (wantedBuild.length && actualBuild.length &&
            ![actualBuild isEqualToString:wantedBuild]) {
            return LCVersionMismatchVerdict(
                strictVersion, declaredClean, wantedBuild,
                actualVersion, actualBuild,
                installedVersion, installedBuild);
        }
        if (wantedBuild.length && !actualBuild.length &&
            strictVersion) {
            // Rollback to a specific build cannot be verified.
            return LCUpdaterIPAIdentityBlocked;
        }
    }
    return LCUpdaterIPAIdentityOK;
}

LCUpdaterIPAIdentityVerdict LCUpdaterIPAIdentityCheck(
    LCUpdaterIPAInfo *info,
    NSString *expectedBundleIdentifier,
    NSString *declaredVersion,
    NSString *declaredBuild,
    BOOL strictVersion) {
    return LCUpdaterIPAIdentityCheckWithInstalled(
        info, expectedBundleIdentifier, declaredVersion,
        declaredBuild, strictVersion, nil, nil);
}
