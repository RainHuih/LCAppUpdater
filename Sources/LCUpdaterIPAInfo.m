#import "LCUpdaterIPAInfo.h"
#import "LCUpdaterVersionOrder.h"
#import <zlib.h>
#include <fcntl.h>
#include <stdlib.h>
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

/// ASCII case-insensitive equality of a name component
/// against a lowercase literal. The identity path's fixed
/// components (Payload, .app, Info.plist) are plain ASCII,
/// so their APFS collisions are case variants; only the
/// app-name component can also collide by Unicode
/// normalization, which the normalized comparison below
/// handles after decoding.
static BOOL LCComponentEqualsCI(const uint8_t *bytes, NSUInteger length,
                                const char *literal) {
    NSUInteger literalLength = strlen(literal);
    if (length != literalLength) return NO;
    for (NSUInteger i = 0; i < length; i++) {
        uint8_t c = bytes[i];
        if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
        if (c != (uint8_t)literal[i]) return NO;
    }
    return YES;
}

static BOOL LCComponentHasSuffixCI(const uint8_t *bytes, NSUInteger length,
                                   const char *suffix) {
    NSUInteger suffixLength = strlen(suffix);
    return length > suffixLength &&
        LCComponentEqualsCI(bytes + length - suffixLength,
                            suffixLength, suffix);
}

/// Unix file type from a central-directory external
/// attributes field, when the writer recorded one. A
/// symlink (or fifo/device/socket) standing where the
/// identity plist or its parent directories belong makes
/// the extracted identity whatever the link target says,
/// not the bytes read here — the installer and this
/// reader would disagree. Type 0 (writers that record
/// only permissions, or DOS attributes) is accepted.
static BOOL LCZipEntryTypeIsAcceptable(uint32_t externalAttrs,
                                       uint16_t versionMadeByHost,
                                       BOOL directory) {
    uint32_t type = (externalAttrs >> 16) & 0170000;
    if (type == 0) return YES;
    if (directory ? type == 0040000 : type == 0100000) {
        return YES;
    }
    // The high bits are a Unix mode only when the writer
    // says so (version-made-by host 3); a DOS/other writer
    // may leave unrelated bits there, and reading them as
    // a fifo/device type falsely rejects its archive. A
    // symlink type is refused whatever the host claims:
    // extractors that honor the attributes would plant a
    // link where the identity was read from.
    return versionMadeByHost != 3 && type != 0120000;
}

/// Resolve zip64 sentinel fields from an extra-field
/// block: values appear in the fixed order uncompressed
/// size, compressed size, local header offset, disk
/// number, each present only when its fixed field holds
/// the sentinel (0xFFFFFFFF, disk 0xFFFF). Any pointer
/// may be NULL for a field the caller does not resolve.
/// Malformed extra structure, or a sentinel with no
/// zip64 value behind it, returns NO — the real size/
/// offset is then unknowable, and guessing the sentinel
/// is how an overlapping entry hid from the range check.
static BOOL LCZip64ResolveExtra(const uint8_t *extra,
                                NSUInteger extraLength,
                                uint64_t *uncompressed,
                                uint64_t *compressed,
                                uint64_t *localOffset,
                                uint64_t *diskNumber) {
    uint64_t *fields[4] = {uncompressed, compressed,
                           localOffset, diskNumber};
    uint64_t sentinels[4] = {0xFFFFFFFFULL, 0xFFFFFFFFULL,
                             0xFFFFFFFFULL, 0xFFFFULL};
    BOOL needed[4];
    BOOL anyNeeded = NO;
    for (int i = 0; i < 4; i++) {
        needed[i] = fields[i] && *fields[i] == sentinels[i];
        anyNeeded = anyNeeded || needed[i];
    }
    const uint8_t *zip64 = NULL;
    NSUInteger zip64Length = 0;
    NSUInteger cursor = 0;
    while (cursor < extraLength) {
        if (extraLength - cursor < 4) return NO;
        uint16_t fieldID = LE16(extra + cursor);
        uint16_t fieldSize = LE16(extra + cursor + 2);
        cursor += 4;
        if (fieldSize > extraLength - cursor) return NO;
        if (fieldID == 0x0001) {
            if (zip64) return NO; // duplicate zip64 field
            zip64 = extra + cursor;
            zip64Length = fieldSize;
        }
        cursor += fieldSize;
    }
    if (!anyNeeded) return YES;
    if (!zip64) return NO;
    NSUInteger offset = 0;
    for (int i = 0; i < 4; i++) {
        if (!needed[i]) continue;
        NSUInteger width = i == 3 ? 4 : 8;
        if (width > zip64Length - offset) return NO;
        uint64_t value = 0;
        for (NSUInteger b = 0; b < width; b++) {
            value |= (uint64_t)zip64[offset + b] << (8 * b);
        }
        *fields[i] = value;
        offset += width;
    }
    return YES;
}

/// Bound the plist parser's work before handing it the
/// bytes: a 4MB Info.plist can nest dict/array tens of
/// thousands deep (XML) or chain that many object
/// references (binary), and the system parser's stack and
/// memory behavior on such input is not ours to trust.
/// Real Info.plists are a few hundred objects and single
/// digit depth. XML entity declarations are refused
/// outright.
static BOOL LCPlistDataIsBounded(NSData *data) {
    const uint8_t *bytes = data.bytes;
    NSUInteger length = data.length;
    if (length >= 8 && memcmp(bytes, "bplist00", 8) == 0) {
        if (length < 40) return NO;
        // Trailer: 6 unused, offsetIntSize, refSize,
        // numObjects (BE64), topObject, offsetTableOffset.
        const uint8_t *trailer = bytes + length - 32;
        uint64_t numObjects = 0, topObject = 0, tableOffset = 0;
        for (int i = 0; i < 8; i++) {
            numObjects = (numObjects << 8) | trailer[8 + i];
            topObject = (topObject << 8) | trailer[16 + i];
            tableOffset = (tableOffset << 8) | trailer[24 + i];
        }
        return numObjects > 0 && numObjects <= 8192 &&
            topObject < numObjects &&
            tableOffset < length - 32;
    }
    if (length && bytes[0] == '<') {
        // XML plist: tag depth and count caps.
        NSUInteger depth = 0, tags = 0, i = 0;
        while (i < length) {
            if (bytes[i] != '<') { i++; continue; }
            if (++tags > 32768) return NO;
            if (i + 1 >= length) return NO;
            uint8_t next = bytes[i + 1];
            if (next == '!' || next == '?') {
                // Comment / DOCTYPE / processing instruction.
                NSUInteger end = i + 2;
                while (end < length && bytes[end] != '>') end++;
                if (end >= length) return NO;
                // No entity declarations, ever.
                for (NSUInteger j = i; j + 8 <= end; j++) {
                    if (memcmp(bytes + j, "<!ENTITY", 8) == 0) {
                        return NO;
                    }
                }
                i = end + 1;
                continue;
            }
            BOOL closing = next == '/';
            NSUInteger end = i + 1;
            uint8_t quote = 0;
            while (end < length) {
                uint8_t c = bytes[end];
                if (quote) {
                    if (c == quote) quote = 0;
                } else if (c == '"' || c == '\'') {
                    quote = c;
                } else if (c == '>') {
                    break;
                }
                end++;
            }
            if (end >= length) return NO;
            BOOL selfClosing = end > i + 1 && bytes[end - 1] == '/';
            if (closing) {
                if (depth == 0) return NO;
                depth--;
            } else if (!selfClosing) {
                if (++depth > 64) return NO;
            }
            i = end + 1;
        }
        return YES;
    }
    // OpenStep-style plist: brace/paren nesting cap,
    // ignoring quoted strings.
    NSUInteger depth = 0;
    BOOL quoted = NO, escaped = NO;
    for (NSUInteger i = 0; i < length; i++) {
        uint8_t c = bytes[i];
        if (quoted) {
            if (escaped) escaped = NO;
            else if (c == '\\') escaped = YES;
            else if (c == '"') quoted = NO;
            continue;
        }
        if (c == '"') quoted = YES;
        else if (c == '{' || c == '(') {
            if (++depth > 64) return NO;
        } else if (c == '}' || c == ')') {
            if (depth == 0) return NO;
            depth--;
        }
    }
    return YES;
}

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
    uint64_t *entryLocals = NULL;
    uint64_t *entryComps = NULL;
    uint64_t *entryUncomps = NULL;
    uint16_t *entryFlags = NULL;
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
        if (cd.length != cdSize) return nil;
        const uint8_t *p = cd.bytes; NSUInteger remaining = cd.length;
        NSString *bestName = nil; uint64_t bestLocal = 0, bestComp = 0, bestUncomp = 0; uint32_t bestCRC = 0; uint16_t bestMethod = 0;
        uint32_t bestExternalAttrs = 0;
        uint16_t bestMadeByHost = 0;
        NSUInteger bestIndex = NSNotFound;
        NSUInteger entriesSeen = 0;
        NSUInteger declaredEntries = LE16(tb+eocd+10);
        // Every entry's local range, for the overlap check
        // below; and the entries that could collide with
        // the identity path on a case/normalization-
        // insensitive filesystem, or stand in for its
        // parent directories as a symlink. Kinds:
        // 0 = Payload/<App>.app/Info.plist shape (any case),
        // 1 = Payload or Payload/<App>.app directory shape,
        // 2 = something under an Info.plist-shaped path.
        entryLocals = malloc(
            sizeof(uint64_t) * MAX(declaredEntries, 1));
        entryComps = malloc(
            sizeof(uint64_t) * MAX(declaredEntries, 1));
        entryFlags = malloc(
            sizeof(uint16_t) * MAX(declaredEntries, 1));
        entryUncomps = malloc(
            sizeof(uint64_t) * MAX(declaredEntries, 1));
        if (!entryLocals || !entryComps || !entryFlags ||
            !entryUncomps) {
            return nil;
        }
        NSMutableArray<NSDictionary *> *candidates =
            [NSMutableArray array];
        while (remaining >= 46) {
            if (LE32(p) != 0x02014b50) return nil; // malformed CD
            entriesSeen++;
            uint16_t madeByHost = LE16(p+4) >> 8;
            uint16_t flags = LE16(p+8);
            uint16_t method = LE16(p+10);
            uint64_t comp = LE32(p+20), uncomp = LE32(p+24);
            uint16_t nameLen = LE16(p+28), extraLen = LE16(p+30), commentLen = LE16(p+32);
            uint64_t local = LE32(p+42);
            uint64_t diskNumber = LE16(p+34);
            uint32_t externalAttrs = LE32(p+38);
            NSUInteger entryLen = 46 + nameLen + extraLen + commentLen;
            if (entryLen > remaining) break;
            if (entriesSeen > declaredEntries) {
                return nil;
            }
            // Real sizes/offset behind zip64 sentinels:
            // the overlap check below must judge the
            // entry the installer extracts, not the
            // 0xFFFFFFFF placeholder.
            if (!LCZip64ResolveExtra(p + 46 + nameLen,
                                     extraLen,
                                     &uncomp, &comp, &local,
                                     &diskNumber) ||
                diskNumber != 0) {
                return nil;
            }
            entryLocals[entriesSeen - 1] = local;
            entryComps[entriesSeen - 1] = comp;
            entryFlags[entriesSeen - 1] = flags;
            entryUncomps[entriesSeen - 1] = uncomp;
            {
                const uint8_t *nb0 = p + 46;
                NSUInteger effLen = nameLen;
                if (effLen && (nb0[effLen - 1] == '/' ||
                               nb0[effLen - 1] == '\\')) effLen--;
                // Component boundaries of the effective
                // name. Backslash counts as a separator:
                // some extractors treat it as one, so
                // "Payload\\Example.app\\Info.plist" can
                // land where the identity is read from
                // while a slash-only scan never sees it.
                NSUInteger slashes = 0, slash1 = NSNotFound,
                           slash2 = NSNotFound;
                for (NSUInteger k = 0; k < effLen; k++) {
                    if (nb0[k] == '/' || nb0[k] == '\\') {
                        if (slashes == 0) slash1 = k;
                        else if (slashes == 1) slash2 = k;
                        slashes++;
                    }
                }
                NSInteger kind = -1;
                if (slashes == 0 &&
                    LCComponentEqualsCI(nb0, effLen, "payload")) {
                    kind = 1;
                } else if (slashes >= 1 &&
                           LCComponentEqualsCI(nb0, slash1,
                                               "payload")) {
                    NSUInteger appStart = slash1 + 1;
                    NSUInteger appEnd = slashes >= 2
                        ? slash2 : effLen;
                    BOOL appShape = LCComponentHasSuffixCI(
                        nb0 + appStart, appEnd - appStart, ".app");
                    if (slashes == 1 && appShape) {
                        kind = 1;
                    } else if (slashes >= 2 && appShape) {
                        NSUInteger leafStart = slash2 + 1;
                        NSUInteger leafEnd = leafStart;
                        while (leafEnd < effLen &&
                               nb0[leafEnd] != '/' &&
                               nb0[leafEnd] != '\\') leafEnd++;
                        if (LCComponentEqualsCI(
                                nb0 + leafStart,
                                leafEnd - leafStart,
                                "info.plist")) {
                            kind = slashes == 2 ? 0 : 2;
                        }
                    }
                }
                if (kind >= 0) {
                    if (candidates.count >= 128) {
                        return nil;
                    }
                    NSData *nameData = [NSData dataWithBytes:nb0
                                                      length:nameLen];
                    [candidates addObject:@{
                        @"name": nameData,
                        @"kind": @(kind),
                        @"attrs": @(externalAttrs),
                        @"host": @(madeByHost),
                        @"index": @(entriesSeen - 1),
                    }];
                }
            }
            // Byte-check Payload/<App>.app/Info.plist before allocating.
            const uint8_t *nb = p + 46;
            BOOL match = nameLen > 21 && memcmp(nb, "Payload/", 8) == 0 &&
                memcmp(nb + nameLen - 11, "/Info.plist", 11) == 0 &&
                memchr(nb + 8, '/', nameLen - 18) == nb + nameLen - 11 &&
                nameLen >= 15 && memcmp(nb + nameLen - 15, ".app", 4) == 0;
            if (match) {
                if (bestName) { // duplicate app plist: ambiguous
                    return nil;
                }
                if (flags & 0x41) { // encrypted entry
                    return nil;
                }
                if (!(uncomp > 0 && uncomp <= 4*1024*1024 && comp <= 4*1024*1024)) {
                    return nil;
                }
                if (method == 0 && comp != uncomp) {
                    return nil;
                }
                bestCRC = LE32(p+16);
                bestExternalAttrs = externalAttrs;
                bestMadeByHost = madeByHost;
                bestIndex = entriesSeen - 1;
                bestName = [[NSString alloc] initWithBytes:nb length:nameLen encoding:NSUTF8StringEncoding];
                if (!bestName) {
                    return nil;
                }
                bestLocal = local; bestComp = comp; bestUncomp = uncomp; bestMethod = method;
            }
            p += entryLen; remaining -= entryLen;
        }
        // CD must be consumed exactly, with the declared
        // entry count: trailing garbage or a truncated
        // directory is malformed, not a partial listing.
        if (remaining != 0 ||
            entriesSeen != declaredEntries || !bestName) {
            return nil;
        }
        // The identity plist itself must be a regular file,
        // and no case/normalization variant of it (or of
        // another app's plist, which the exact-duplicate
        // rule already refuses) may share the archive: on
        // APFS the variant and the exact name are one file,
        // extraction order decides which identity installs,
        // and it need not be the one read here. A symlink
        // Payload or <App>.app directory likewise redirects
        // the extracted identity away from these bytes.
        if (!LCZipEntryTypeIsAcceptable(bestExternalAttrs,
                                        bestMadeByHost, NO)) {
            return nil;
        }
        {
            NSString *bestKey = [[bestName
                precomposedStringWithCanonicalMapping]
                lowercaseString];
            NSString *appDirKey = [bestKey
                substringToIndex:bestKey.length -
                    [@"/info.plist" length]];
            for (NSDictionary *candidate in candidates) {
                NSData *nameData = candidate[@"name"];
                NSInteger kind = [candidate[@"kind"] integerValue];
                uint32_t attrs =
                    [candidate[@"attrs"] unsignedIntValue];
                uint16_t host =
                    [candidate[@"host"] unsignedShortValue];
                NSUInteger index =
                    [candidate[@"index"] unsignedIntegerValue];
                NSString *name = [[NSString alloc]
                    initWithData:nameData
                        encoding:NSUTF8StringEncoding];
                if (!name) {
                    return nil;
                }
                NSString *trimmed = ([name hasSuffix:@"/"] ||
                                     [name hasSuffix:@"\\"])
                    ? [name substringToIndex:name.length - 1]
                    : name;
                trimmed = [trimmed
                    stringByReplacingOccurrencesOfString:@"\\"
                                              withString:@"/"];
                NSString *key = [[trimmed
                    precomposedStringWithCanonicalMapping]
                    lowercaseString];
                BOOL reject = NO;
                if (kind == 0) {
                    // Only the exact entry itself may have
                    // this shape.
                    reject = index != bestIndex;
                } else if (kind == 2) {
                    reject = [key hasPrefix:
                        [bestKey stringByAppendingString:@"/"]];
                } else if ([key isEqualToString:@"payload"] ||
                           [key isEqualToString:appDirKey]) {
                    reject = !LCZipEntryTypeIsAcceptable(
                        attrs, host, YES);
                }
                if (reject) {
                    return nil;
                }
            }
        }
        [fh seekToFileOffset:bestLocal];
        NSData *lh = [fh readDataOfLength:30];
        if (lh.length < 30 || LE32(lh.bytes) != 0x04034b50) return nil;
        const uint8_t *lb = lh.bytes;
        uint16_t ln = LE16(lb+26), le = LE16(lb+28);
        if (LE16(lb+8) != bestMethod) return nil;
        if (LE16(lb+6) & 0x41) return nil; // encrypted
        uint32_t lcrc = LE32(lb+14);
        if (lcrc && lcrc != bestCRC) return nil;
        uint64_t lcomp = LE32(lb+18), luncomp = LE32(lb+22);
        unsigned long long dataOff = (unsigned long long)bestLocal + 30 + ln + le;
        // Local name + extra, for the name check and any
        // zip64 sizes behind local sentinels.
        [fh seekToFileOffset:bestLocal + 30];
        NSData *lnameExtra = [fh readDataOfLength:(NSUInteger)ln + le];
        if (lnameExtra.length != (NSUInteger)ln + le) return nil;
        NSData *lname = [lnameExtra subdataWithRange:
            NSMakeRange(0, ln)];
        if (![lname isEqualToData:[bestName dataUsingEncoding:NSUTF8StringEncoding]]) return nil;
        if (!LCZip64ResolveExtra(
                (const uint8_t *)lnameExtra.bytes + ln, le,
                &luncomp, &lcomp, NULL, NULL)) return nil;
        if ((lcomp && lcomp != bestComp) || (luncomp && luncomp != bestUncomp)) return nil;
        // The identity bytes must lie wholly before the
        // central directory and overlap no other entry's
        // local range: bytes that double as another
        // entry's data (or as directory structure) are
        // read as identity here and as something else by
        // the installer. The other entry's span is its
        // full local record — header, name, extra,
        // compressed data, and data descriptor when
        // flagged — not the 30+comp minimum: an identity
        // range parked in another entry's name/extra
        // tail passed the minimum-span check.
        if (dataOff + bestComp > cdOffset) return nil;
        uint64_t identityEnd = dataOff + bestComp;
        for (NSUInteger i = 0; i < entriesSeen; i++) {
            if (i == bestIndex) continue;
            uint64_t otherStart = entryLocals[i];
            uint64_t otherComp = entryComps[i];
            // Widest descriptor (zip64 sizes + signature);
            // the actual length is resolved below once the
            // local header is read. Assuming 24 for every
            // flagged entry overestimated the span of the
            // common 16-byte descriptor by 8 and falsely
            // overlapped an identity plist packed directly
            // after it (streaming writers such as CI-built
            // unsigned IPAs emit descriptor-flagged entries
            // back to back).
            uint64_t widestDescriptor =
                (entryFlags[i] & 0x8) ? 24 : 0;
            // Widest span the local name/extra lengths
            // (u16 each) could give this entry; only an
            // entry that could reach the identity range
            // is worth a local-header read.
            uint64_t widestEnd = otherStart + 30 + 65535 +
                65535 + otherComp + widestDescriptor;
            if (otherStart >= identityEnd ||
                widestEnd <= bestLocal) continue;
            [fh seekToFileOffset:otherStart];
            NSData *olh = [fh readDataOfLength:30];
            if (olh.length < 30 ||
                LE32(olh.bytes) != 0x04034b50) return nil;
            const uint8_t *ob = olh.bytes;
            uint64_t otherDataEnd = otherStart + 30 +
                LE16(ob+26) + LE16(ob+28) + otherComp;
            uint64_t descriptorBytes = 0;
            if (entryFlags[i] & 0x8) {
                // Descriptor: optional PK\x07\x08 signature,
                // CRC, then compressed/uncompressed sizes —
                // 8-byte sizes only for a zip64 entry
                // (version-needed 45 or a size at the
                // sentinel), 4-byte otherwise.
                BOOL zip64 = LE16(ob+4) >= 45 ||
                    otherComp >= 0xFFFFFFFFULL ||
                    entryUncomps[i] >= 0xFFFFFFFFULL;
                descriptorBytes = zip64 ? 20 : 12;
                [fh seekToFileOffset:otherDataEnd];
                NSData *sig = [fh readDataOfLength:4];
                if (sig.length == 4 &&
                    LE32(sig.bytes) == 0x08074b50) {
                    descriptorBytes += 4;
                }
            }
            uint64_t otherEnd = otherDataEnd + descriptorBytes;
            if (otherStart < identityEnd &&
                bestLocal < otherEnd) return nil;
        }
        [fh seekToFileOffset:dataOff];
        NSData *compData = [fh readDataOfLength:(NSUInteger)bestComp];
        if (compData.length != bestComp) return nil;
        NSData *plistData = nil;
        if (bestMethod == 0) {
            plistData = compData;
        } else if (bestMethod == 8) {
            NSMutableData *out = [NSMutableData dataWithLength:(NSUInteger)bestUncomp];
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
        if (!LCPlistDataIsBounded(plistData)) return nil;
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
        free(entryLocals);
        free(entryComps);
        free(entryFlags);
        free(entryUncomps);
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

/// Numeric base of a version ("0.1-dev.5" -> "0.1",
/// "1.2.3b1" -> "1.2.3"); nil when no numeric lead.
static NSString *LCVersionBase(NSString *value) {
    NSString *clean = nil;
    LCSplitVersionBuild(value, &clean, NULL);
    NSUInteger i = 0;
    while (i < clean.length) {
        unichar c = [clean characterAtIndex:i];
        if ((c < '0' || c > '9') && c != '.') break;
        i++;
    }
    if (!i) return nil;
    NSString *base = [clean substringToIndex:i];
    while ([base hasSuffix:@"."]) {
        base = [base substringToIndex:base.length - 1];
    }
    return base.length ? base : nil;
}

/// YES when declared and actual share a numeric base and
/// differ only by a suffix ("v0.1-dev.5" tag vs IPA "0.1",
/// or the reverse): the same release, not a mismatch. The
/// suffix rank (prerelease < release) must not turn this
/// into a direction inversion against the installed base.
static BOOL LCVersionBaseMatches(NSString *declared,
                                 NSString *actual) {
    NSString *declaredBase = LCVersionBase(declared);
    NSString *actualBase = LCVersionBase(actual);
    if (!declaredBase.length || !actualBase.length) return NO;
    NSMutableArray<NSString *> *d =
        [[declaredBase componentsSeparatedByString:@"."] mutableCopy];
    NSMutableArray<NSString *> *a =
        [[actualBase componentsSeparatedByString:@"."] mutableCopy];
    while (d.count > 2 && [d.lastObject isEqualToString:@"0"]) {
        [d removeLastObject];
    }
    while (a.count > 2 && [a.lastObject isEqualToString:@"0"]) {
        [a removeLastObject];
    }
    if (d.count != a.count) return NO;
    for (NSUInteger i = 0; i < d.count; i++) {
        if ([d[i] longLongValue] != [a[i] longLongValue]) return NO;
    }
    return YES;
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
    // Same numeric base, suffix-only difference: never an
    // inversion (prerelease rank vs release base fakes one).
    if ([declaredClean caseInsensitiveCompare:actualVersion] !=
            NSOrderedSame &&
        LCVersionBaseMatches(declaredClean, actualVersion)) {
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
            // Readable bundle mismatch: warn-and-allow via the
            // confirm card, which shows expected vs actual, on
            // every install incl. rollback/backup-guarded.
            // Sources declare synthetic/stale bundle IDs (an
            // encrypted source, a listing that never updated
            // after the app changed its ID), so a mismatch
            // alone must not hard-reject, delete, or fall back;
            // the user decides on the card, and confirming
            // binds the actual bundle to the source on proven
            // install. The version checks below still run
            // (expected bundle dropped): a strict direction
            // inversion or unverifiable version still blocks.
            LCUpdaterIPAIdentityVerdict versionVerdict =
                LCUpdaterIPAIdentityCheckWithInstalled(
                    info, nil, declaredVersion, declaredBuild,
                    strictVersion, installedVersion,
                    installedBuild);
            return versionVerdict == LCUpdaterIPAIdentityOK
                ? LCUpdaterIPAIdentityWarning
                : versionVerdict;
        }
    }
    NSString *actualVersion = LCTrimmedOrNil(info.version);
    NSString *actualBuild = LCTrimmedOrNil(info.buildVersion);
    if (!declaredClean.length && !wantedBuild.length) {
        // Nothing declared to verify the version against:
        // an ordinary install proceeds on bundle identity
        // alone, but a strict (rollback/backup-guarded)
        // install must not report an unverifiable version
        // as OK — warn so the confirm card shows it.
        return strictVersion ? LCUpdaterIPAIdentityWarning
                             : LCUpdaterIPAIdentityOK;
    }
    if (!declaredClean.length && wantedBuild.length) {
        // Build-only declaration: the build is the identity
        // to verify (it used to fall through unchecked).
        if (!actualBuild.length) {
            return strictVersion ? LCUpdaterIPAIdentityBlocked
                                 : LCUpdaterIPAIdentityWarning;
        }
        if ([actualBuild isEqualToString:wantedBuild]) {
            return LCUpdaterIPAIdentityOK;
        }
        if (!strictVersion) {
            return LCUpdaterIPAIdentityWarning;
        }
        NSString *installedClean = nil;
        NSString *installedSuffixBuild = nil;
        LCSplitVersionBuild(installedVersion, &installedClean,
                            &installedSuffixBuild);
        NSString *installedWantedBuild =
            LCTrimmedOrNil(installedBuild) ?: installedSuffixBuild;
        if (!installedWantedBuild.length) {
            return LCUpdaterIPAIdentityWarning;
        }
        NSComparisonResult declaredVsInstalled =
            LCUpdaterVersionCompare(nil, wantedBuild,
                                    nil, installedWantedBuild);
        NSComparisonResult actualVsInstalled =
            LCUpdaterVersionCompare(nil, actualBuild,
                                    nil, installedWantedBuild);
        BOOL inverted =
            (declaredVsInstalled == NSOrderedDescending &&
             actualVsInstalled == NSOrderedAscending) ||
            (declaredVsInstalled == NSOrderedAscending &&
             actualVsInstalled == NSOrderedDescending);
        return inverted ? LCUpdaterIPAIdentityBlocked
                        : LCUpdaterIPAIdentityWarning;
    }
    if (declaredClean.length) {
        if (!actualVersion.length) {
            // No actual version to verify or warn about: strict
            // installs fail closed, ordinary installs warn.
            return strictVersion ? LCUpdaterIPAIdentityBlocked
                                 : LCUpdaterIPAIdentityWarning;
        }
        // Base-equal suffix difference ("v0.1-dev.5" tag,
        // IPA "0.1") is the same release: match, no warning.
        BOOL versionMatchesDirectly =
            [actualVersion caseInsensitiveCompare:declaredClean] ==
                NSOrderedSame ||
            LCVersionBaseMatches(declaredClean, actualVersion);
        // Some listings declare the build as the version.
        BOOL versionMatchesViaBuild = !versionMatchesDirectly &&
            actualBuild.length &&
            [actualBuild caseInsensitiveCompare:declaredClean] ==
                NSOrderedSame && !wantedBuild.length;
        if (versionMatchesViaBuild && strictVersion) {
            // The build matches but the actual version was
            // never compared: a strict install whose actual
            // version downgrades below the installed one
            // (declared build newer, actual version older)
            // is the direction inversion strict mode exists
            // to block, and an unknown installed version
            // cannot prove it safe. Only an actual version
            // at or above the installed one is OK.
            NSString *installedClean = nil;
            NSString *installedSuffixBuild = nil;
            LCSplitVersionBuild(installedVersion, &installedClean,
                                &installedSuffixBuild);
            if (!installedClean.length ||
                !LCUpdaterVersionsAreComparable(actualVersion,
                                                installedClean) ||
                ([installedClean containsString:@"."] &&
                 ![actualVersion containsString:@"."])) {
                return LCUpdaterIPAIdentityWarning;
            }
            NSComparisonResult actualVsInstalled =
                LCUpdaterVersionCompare(actualVersion, nil,
                                        installedClean, nil);
            if (actualVsInstalled == NSOrderedAscending) {
                return LCUpdaterIPAIdentityBlocked;
            }
            return LCUpdaterIPAIdentityOK;
        }
        if (!versionMatchesDirectly && !versionMatchesViaBuild) {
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
        if (wantedBuild.length && !actualBuild.length) {
            // A declared build the IPA does not carry
            // cannot be verified: strict blocks, ordinary
            // warns instead of reporting OK.
            return strictVersion ? LCUpdaterIPAIdentityBlocked
                                 : LCUpdaterIPAIdentityWarning;
        }
    }
    return LCUpdaterIPAIdentityOK;
}

