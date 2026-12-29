#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterDownloadSpeedPolicy.h"
#import "LCUpdaterIPAInfo.h"
#include <math.h>
#import <zlib.h>

// Test-only convenience wrappers over the production
// variants (moved out of Sources/ in the dead-code
// cleanup; production calls the fuller entry points).

static LCUpdaterIPAIdentityVerdict LCUpdaterIPAIdentityCheck(
    LCUpdaterIPAInfo *info,
    NSString *expectedBundleIdentifier,
    NSString *declaredVersion,
    NSString *declaredBuild,
    BOOL strictVersion) {
    return LCUpdaterIPAIdentityCheckWithInstalled(
        info, expectedBundleIdentifier, declaredVersion,
        declaredBuild, strictVersion, nil, nil);
}
static int fails=0;
#define CHECK(c) do{if(!(c)){fprintf(stderr, "FAIL: %s\n", #c);fails++;}}while(0)
// Build a minimal stored-method zip with one entry.
static NSData *MakeZip(NSString *name, NSData *data){
 NSMutableData *out=[NSMutableData data];
 uint32_t crc=(uint32_t)crc32(crc32(0L,Z_NULL,0),data.bytes,(uInt)data.length);
 struct __attribute__((packed)){uint32_t sig;uint16_t ver,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el;} lh={0x04034b50,20,0,0,0,0,crc,(uint32_t)data.length,(uint32_t)data.length,(uint16_t)name.length,0};
 [out appendBytes:&lh length:sizeof(lh)];[out appendData:[name dataUsingEncoding:NSUTF8StringEncoding]];[out appendData:data];
 NSUInteger cdOffset=out.length;
 struct __attribute__((packed)){uint32_t sig;uint16_t vmade,vneed,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el,cl,disk;uint16_t iattr;uint32_t eattr,local;} cd={0x02014b50,20,20,0,0,0,0,crc,(uint32_t)data.length,(uint32_t)data.length,(uint16_t)name.length,0,0,0,0,0,0};
 [out appendBytes:&cd length:sizeof(cd)];[out appendData:[name dataUsingEncoding:NSUTF8StringEncoding]];
 NSUInteger cdSize=out.length-cdOffset;
 struct __attribute__((packed)){uint32_t sig;uint16_t disk,cddisk,entries,total;uint32_t size,offset;uint16_t comment;} eo={0x06054b50,0,0,1,1,(uint32_t)cdSize,(uint32_t)cdOffset,0};
 [out appendBytes:&eo length:sizeof(eo)];
 return out;
}

// Multi-entry stored zip; entries are name/data/attrs triples.
static NSData *MakeZipEntries(NSArray *entries){
 NSMutableData *zip=[NSMutableData data];
 NSMutableArray *cds=[NSMutableArray array];
 for (NSArray *entry in entries) {
  NSData *nameData=[entry[0] dataUsingEncoding:NSUTF8StringEncoding];
  NSData *data=entry[1];
  uint32_t crc=(uint32_t)crc32(crc32(0L,Z_NULL,0),data.bytes,(uInt)data.length);
  NSUInteger local=zip.length;
  struct __attribute__((packed)){uint32_t sig;uint16_t ver,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el;}
   lh={0x04034b50,20,0,0,0,0,crc,(uint32_t)data.length,(uint32_t)data.length,(uint16_t)nameData.length,0};
  [zip appendBytes:&lh length:sizeof(lh)];[zip appendData:nameData];[zip appendData:data];
  [cds addObject:@[nameData,data,entry[2],@(crc),@(local)]];
 }
 NSUInteger cdOffset=zip.length;
 for (NSArray *cd in cds) {
  NSData *nameData=cd[0]; NSData *data=cd[1];
  struct __attribute__((packed)){uint32_t sig;uint16_t vmade,vneed,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el,cl,disk;uint16_t iattr;uint32_t eattr,local;}
   c={0x02014b50,(3<<8)|20,20,0,0,0,0,[cd[3] unsignedIntValue],(uint32_t)data.length,(uint32_t)data.length,(uint16_t)nameData.length,0,0,0,0,[cd[2] unsignedIntValue],[cd[4] unsignedIntValue]};
  [zip appendBytes:&c length:sizeof(c)];[zip appendData:nameData];
 }
 NSUInteger cdSize=zip.length-cdOffset;
 struct __attribute__((packed)){uint32_t sig;uint16_t disk,cddisk,entries,total;uint32_t size,offset;uint16_t comment;}
  eo={0x06054b50,0,0,(uint16_t)cds.count,(uint16_t)cds.count,(uint32_t)cdSize,(uint32_t)cdOffset,0};
 [zip appendBytes:&eo length:sizeof(eo)];
 return zip;
}

// Stored zip whose first entry is descriptor-flagged (bit 3,
// local crc/sizes zero, descriptor after the data) packed
// directly before the identity plist — the layout streaming
// writers emit. Descriptor is 16 bytes with signature, 12
// without; neither may read as overlapping the plist.
static NSData *MakeZipDescriptorBeforePlist(NSData *pd, BOOL withSig){
 NSMutableData *zip=[NSMutableData data];
 NSData *blobName=[@"Payload/Example.app/blob" dataUsingEncoding:NSUTF8StringEncoding];
 NSData *blob=[@"blob-data" dataUsingEncoding:NSUTF8StringEncoding];
 uint32_t blobCRC=(uint32_t)crc32(crc32(0L,Z_NULL,0),blob.bytes,(uInt)blob.length);
 struct __attribute__((packed)){uint32_t sig;uint16_t ver,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el;}
  lh1={0x04034b50,20,0x8,0,0,0,0,0,0,(uint16_t)blobName.length,0};
 [zip appendBytes:&lh1 length:sizeof(lh1)];[zip appendData:blobName];[zip appendData:blob];
 if(withSig){uint32_t dsig=0x08074b50;[zip appendBytes:&dsig length:4];}
 uint32_t dvals[3]={blobCRC,(uint32_t)blob.length,(uint32_t)blob.length};
 [zip appendBytes:dvals length:sizeof(dvals)];
 NSData *nameData=[@"Payload/Example.app/Info.plist" dataUsingEncoding:NSUTF8StringEncoding];
 uint32_t crc=(uint32_t)crc32(crc32(0L,Z_NULL,0),pd.bytes,(uInt)pd.length);
 NSUInteger plistLocal=zip.length;
 struct __attribute__((packed)){uint32_t sig;uint16_t ver,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el;}
  lh2={0x04034b50,20,0,0,0,0,crc,(uint32_t)pd.length,(uint32_t)pd.length,(uint16_t)nameData.length,0};
 [zip appendBytes:&lh2 length:sizeof(lh2)];[zip appendData:nameData];[zip appendData:pd];
 NSUInteger cdOffset=zip.length;
 struct __attribute__((packed)){uint32_t sig;uint16_t vmade,vneed,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el,cl,disk;uint16_t iattr;uint32_t eattr,local;}
  cd1={0x02014b50,(3<<8)|20,20,0x8,0,0,0,blobCRC,(uint32_t)blob.length,(uint32_t)blob.length,(uint16_t)blobName.length,0,0,0,0,0100644<<16,0};
 [zip appendBytes:&cd1 length:sizeof(cd1)];[zip appendData:blobName];
 struct __attribute__((packed)){uint32_t sig;uint16_t vmade,vneed,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el,cl,disk;uint16_t iattr;uint32_t eattr,local;}
  cd2={0x02014b50,(3<<8)|20,20,0,0,0,0,crc,(uint32_t)pd.length,(uint32_t)pd.length,(uint16_t)nameData.length,0,0,0,0,0100644<<16,(uint32_t)plistLocal};
 [zip appendBytes:&cd2 length:sizeof(cd2)];[zip appendData:nameData];
 NSUInteger cdSize=zip.length-cdOffset;
 struct __attribute__((packed)){uint32_t sig;uint16_t disk,cddisk,entries,total;uint32_t size,offset;uint16_t comment;}
  eo={0x06054b50,0,0,2,2,(uint32_t)cdSize,(uint32_t)cdOffset,0};
 [zip appendBytes:&eo length:sizeof(eo)];
 return zip;
}

int main(void){@autoreleasepool{
 CHECK(fabs(LCUpdaterSmoothedSpeed(0,100)-100)<0.001);
 CHECK(fabs(LCUpdaterSmoothedSpeed(100,200)-130)<0.001);
 CHECK(LCUpdaterSmoothedSpeed(100,0)==100);
 CHECK(LCUpdaterSmoothedSpeed(0,-5)==0);
 CHECK(fabs(LCUpdaterDownloadETASeconds(50,150,10)-10)<0.001);
 CHECK(LCUpdaterDownloadETASeconds(0,0,10)==-1);
 CHECK(LCUpdaterDownloadETASeconds(0,100,0)==-1);
 CHECK(LCUpdaterDownloadETASeconds(100,100,10)==0);
 CHECK(LCUpdaterSmoothedSpeed(100,NAN)==100);
 CHECK(LCUpdaterSmoothedSpeed(100,INFINITY)==100);
 CHECK(fabs(LCUpdaterSmoothedSpeed(NAN,100)-100)<0.001);
 CHECK(LCUpdaterDownloadETASeconds(0,100,NAN)==-1);
 CHECK(LCUpdaterDownloadETASeconds(0,100,INFINITY)==-1);
 CHECK(LCUpdaterDownloadETASeconds(0,INT64_MAX,1e-320)==-1);
 CHECK(fabs(LCUpdaterDownloadETASeconds(-50,100,10)-10)<0.001);
 NSDictionary *plist=@{@"CFBundleIdentifier":@"com.example.app",@"CFBundleShortVersionString":@"2.3.4",@"CFBundleVersion":@"56",@"CFBundleDisplayName":@"Example",@"MinimumOSVersion":@"15.0"};
 NSData *pd=[NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
 NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"lc-test-%@.ipa",NSUUID.UUID.UUIDString]];
 [MakeZip(@"Payload/Example.app/Info.plist",pd) writeToFile:path atomically:YES];
 LCUpdaterIPAInfo *info=LCUpdaterReadIPAInfo(path);
 CHECK(info!=nil);
 CHECK([info.bundleIdentifier isEqualToString:@"com.example.app"]);
 CHECK([info.version isEqualToString:@"2.3.4"]);
 CHECK([info.buildVersion isEqualToString:@"56"]);
 CHECK([info.minimumOSVersion isEqualToString:@"15.0"]);
 CHECK(info.fileSize>0);
 // Nested appex plist must not be picked; garbage nil.
 [MakeZip(@"Payload/Example.app/PlugIns/X.appex/Info.plist",pd) writeToFile:path atomically:YES];
 CHECK(LCUpdaterReadIPAInfo(path)==nil);
 [@"not a zip" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
 CHECK(LCUpdaterReadIPAInfo(path)==nil);
 // CRC mismatch (corrupted stored plist) is malformed.
 { NSMutableData *bad=[MakeZip(@"Payload/Example.app/Info.plist",pd) mutableCopy];
   uint8_t *bytes=bad.mutableBytes; bytes[30+29+pd.length-1]^=0xFF; // last plist byte
   [bad writeToFile:path atomically:YES];
   CHECK(LCUpdaterReadIPAInfo(path)==nil); }
 // B4 identity verdicts.
 LCUpdaterIPAInfo *ident=[[LCUpdaterIPAInfo alloc]init];
 ident.bundleIdentifier=@"com.example.app"; ident.version=@"1.2.3"; ident.buildVersion=@"45";
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.example.app",@"1.2.3",nil,NO)==LCUpdaterIPAIdentityOK);
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.example.app",@"1.2.3 (45)",nil,YES)==LCUpdaterIPAIdentityOK);
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.example.app",@"1.2.3",@"45",YES)==LCUpdaterIPAIdentityOK);
 // Readable bundle mismatch (incl. synthetic encrypted-source
 // IDs, stale listings) warns on every install, strict
 // rollback/backup included: confirm card shows expected vs
 // actual, user decides. Never blocks by itself.
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.other.app",@"1.2.3",nil,NO)==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.other.app",@"1.2.3",nil,YES)==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.linkstore.app51346.51346",@"25.0.0",nil,NO)==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.linkstore.app51346.51346",@"25.0.0",nil,YES)==LCUpdaterIPAIdentityWarning);
 // Declared size mismatch alone warns (never rejects); invalid
 // declarations and exact sizes do not warn.
 CHECK(LCUpdaterDeclaredSizeMismatch(@171000000,179000000)==YES);
 CHECK(LCUpdaterDeclaredSizeMismatch(@179000000,179000000)==NO);
 CHECK(LCUpdaterDeclaredSizeMismatch(nil,179000000)==NO);
 CHECK(LCUpdaterDeclaredSizeMismatch(@0,179000000)==NO);
 CHECK(LCUpdaterDeclaredSizeMismatch(@171.5,179000000)==NO);
 CHECK(LCUpdaterDeclaredSizeMismatch(@171000000,0)==NO);
 // Tag != actual version/build warns and may proceed even
 // strict (backup/rollback); unreadable blocks.
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.example.app",@"1.2.4",nil,NO)==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.example.app",@"1.2.4",nil,YES)==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.example.app",@"1.2.3",@"46",YES)==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheck(nil,@"com.example.app",@"1.2.3",nil,NO)==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheck(nil,@"com.example.app",@"1.2.3",nil,YES)==LCUpdaterIPAIdentityBlocked);
 LCUpdaterIPAInfo *noBundle=[[LCUpdaterIPAInfo alloc]init];
 noBundle.version=@"1.2.3"; noBundle.buildVersion=@"45";
 CHECK(LCUpdaterIPAIdentityCheck(noBundle,@"com.example.app",@"1.2.3",nil,YES)==LCUpdaterIPAIdentityBlocked);
 CHECK(LCUpdaterIPAIdentityCheck(noBundle,@"com.example.app",@"1.2.3",nil,NO)==LCUpdaterIPAIdentityWarning);
 // Direction safety (strict, installed 1.2.2): update to a
 // newer actual under a mismatched tag warns; an "update"
 // whose actual downgrades below installed blocks; rollback
 // to an older actual warns; a "rollback" whose actual is
 // newer than installed blocks; same-version reinstall and
 // unknown installed only warn; ordinary never blocks.
 LCUpdaterIPAInfo *actualNewer=[[LCUpdaterIPAInfo alloc]init];
 actualNewer.bundleIdentifier=@"com.example.app"; actualNewer.version=@"1.2.5"; actualNewer.buildVersion=@"50";
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(actualNewer,@"com.example.app",@"1.2.4",nil,YES,@"1.2.2",@"40")==LCUpdaterIPAIdentityWarning);
 LCUpdaterIPAInfo *actualOlder=[[LCUpdaterIPAInfo alloc]init];
 actualOlder.bundleIdentifier=@"com.example.app"; actualOlder.version=@"1.2.1"; actualOlder.buildVersion=@"39";
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(actualOlder,@"com.example.app",@"1.2.4",nil,YES,@"1.2.2",@"40")==LCUpdaterIPAIdentityBlocked);
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(actualOlder,@"com.example.app",@"1.2.4",nil,NO,@"1.2.2",@"40")==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(actualOlder,@"com.example.app",@"1.2.0",nil,YES,@"1.2.2",@"40")==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(actualNewer,@"com.example.app",@"1.2.0",nil,YES,@"1.2.2",@"40")==LCUpdaterIPAIdentityBlocked);
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(ident,@"com.example.app",@"1.2.4",nil,YES,@"1.2.3",@"45")==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(actualOlder,@"com.example.app",@"1.2.4",nil,YES,nil,nil)==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(actualOlder,@"com.example.app",@"1.2.4",nil,YES,@"1.2.2 (40)",nil)==LCUpdaterIPAIdentityBlocked);
 // Bundle mismatch does not mask direction safety: strict
 // mismatch + inverted actual still blocks; mismatch +
 // same-direction actual only warns.
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(actualOlder,@"com.other.app",@"1.2.4",nil,YES,@"1.2.2",@"40")==LCUpdaterIPAIdentityBlocked);
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(actualNewer,@"com.other.app",@"1.2.4",nil,YES,@"1.2.2",@"40")==LCUpdaterIPAIdentityWarning);
 // Build-only direction: declared build newer than installed,
 // actual build older, blocks; actual build newer warns.
 LCUpdaterIPAInfo *buildOlder=[[LCUpdaterIPAInfo alloc]init];
 buildOlder.bundleIdentifier=@"com.example.app"; buildOlder.version=@"1.2.3"; buildOlder.buildVersion=@"44";
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(buildOlder,@"com.example.app",@"1.2.3",@"46",YES,@"1.2.3",@"45")==LCUpdaterIPAIdentityBlocked);
 LCUpdaterIPAInfo *buildNewer=[[LCUpdaterIPAInfo alloc]init];
 buildNewer.bundleIdentifier=@"com.example.app"; buildNewer.version=@"1.2.3"; buildNewer.buildVersion=@"47";
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(buildNewer,@"com.example.app",@"1.2.3",@"46",YES,@"1.2.3",@"45")==LCUpdaterIPAIdentityWarning);
 // Base-equal suffix difference: prerelease tag vs base IPA
 // version is the same release (OK, incl. strict update
 // where suffix rank would fake a direction inversion);
 // reverse spelling too; different base still warns/blocks.
 LCUpdaterIPAInfo *devBase=[[LCUpdaterIPAInfo alloc]init];
 devBase.bundleIdentifier=@"com.example.app"; devBase.version=@"0.1"; devBase.buildVersion=@"5";
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(devBase,@"com.example.app",@"v0.1-dev.5",nil,YES,@"0.1",@"4")==LCUpdaterIPAIdentityOK);
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(devBase,@"com.example.app",@"0.1-dev.5",nil,NO,nil,nil)==LCUpdaterIPAIdentityOK);
 LCUpdaterIPAInfo *devActual=[[LCUpdaterIPAInfo alloc]init];
 devActual.bundleIdentifier=@"com.example.app"; devActual.version=@"0.1-dev.5"; devActual.buildVersion=@"5";
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(devActual,@"com.example.app",@"0.1",nil,YES,@"0.1",@"4")==LCUpdaterIPAIdentityOK);
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(devBase,@"com.example.app",@"v0.2-dev.1",nil,YES,@"0.1",@"4")==LCUpdaterIPAIdentityWarning);
 // M4/m9: symlink and case/normalization-variant identity
 // entries, overlapping local ranges, deep plist.
 {
  // Multi-entry stored zip with per-entry external attrs.
  // (Built inline: entries are name/data/attrs triples.)
  NSArray *variantCases = @[
   // symlink Info.plist: identity bytes are a link target
   @[@[@"Payload/Example.app/Info.plist", pd, @(0120777 << 16)]],
   // fifo Info.plist
   @[@[@"Payload/Example.app/Info.plist", pd, @(0010644 << 16)]],
   // case variant beside the exact entry
   @[@[@"Payload/Example.app/Info.plist", pd, @0],
     @[@"Payload/Example.app/info.plist", pd, @0]],
   @[@[@"Payload/Example.app/Info.plist", pd, @0],
     @[@"payload/Example.app/Info.plist", pd, @0]],
   // another app's variant plist
   @[@[@"Payload/Example.app/Info.plist", pd, @0],
     @[@"Payload/Other.app/info.plist", pd, @0]],
   // symlink parent directories
   @[@[@"Payload/", [NSData data], @(0120777 << 16)],
     @[@"Payload/Example.app/Info.plist", pd, @0]],
   @[@[@"Payload/Example.app/", [NSData data], @(0120777 << 16)],
     @[@"Payload/Example.app/Info.plist", pd, @0]],
   // something under the identity plist path
   @[@[@"Payload/Example.app/Info.plist", pd, @0],
     @[@"Payload/Example.app/Info.plist/evil", pd, @0]],
  ];
  for (NSArray *entries in variantCases) {
   NSMutableData *zip = [NSMutableData data];
   NSMutableArray *cds = [NSMutableArray array];
   for (NSArray *entry in entries) {
    NSData *nameData = [entry[0] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *data = entry[1];
    uint32_t crc = (uint32_t)crc32(crc32(0L,Z_NULL,0), data.bytes,
                                   (uInt)data.length);
    NSUInteger local = zip.length;
    struct __attribute__((packed)){uint32_t sig;uint16_t ver,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el;}
      lh = {0x04034b50,20,0,0,0,0,crc,(uint32_t)data.length,
            (uint32_t)data.length,(uint16_t)nameData.length,0};
    [zip appendBytes:&lh length:sizeof(lh)];
    [zip appendData:nameData];
    [zip appendData:data];
    [cds addObject:@[nameData, data, entry[2], @(crc), @(local)]];
   }
   NSUInteger cdOffset = zip.length;
   for (NSArray *cd in cds) {
    NSData *nameData = cd[0];
    NSData *data = cd[1];
    struct __attribute__((packed)){uint32_t sig;uint16_t vmade,vneed,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el,cl,disk;uint16_t iattr;uint32_t eattr,local;}
      c = {0x02014b50,(3<<8)|20,20,0,0,0,0,[cd[3] unsignedIntValue],
           (uint32_t)data.length,(uint32_t)data.length,
           (uint16_t)nameData.length,0,0,0,0,
           [cd[2] unsignedIntValue],[cd[4] unsignedIntValue]};
    [zip appendBytes:&c length:sizeof(c)];
    [zip appendData:nameData];
   }
   NSUInteger cdSize = zip.length - cdOffset;
   struct __attribute__((packed)){uint32_t sig;uint16_t disk,cddisk,entries,total;uint32_t size,offset;uint16_t comment;}
     eo = {0x06054b50,0,0,(uint16_t)cds.count,(uint16_t)cds.count,
           (uint32_t)cdSize,(uint32_t)cdOffset,0};
   [zip appendBytes:&eo length:sizeof(eo)];
   [zip writeToFile:path atomically:YES];
   CHECK(LCUpdaterReadIPAInfo(path)==nil);
  }
  // Regular-file attrs and directory attrs are accepted.
  {
   NSMutableData *zip = [NSMutableData data];
   NSArray *entries = @[
    @[@"Payload/", [NSData data], @(0040755 << 16)],
    @[@"Payload/Example.app/", [NSData data], @(0040755 << 16)],
    @[@"Payload/Example.app/Info.plist", pd, @(0100644 << 16)],
   ];
   NSMutableArray *cds = [NSMutableArray array];
   for (NSArray *entry in entries) {
    NSData *nameData = [entry[0] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *data = entry[1];
    uint32_t crc = (uint32_t)crc32(crc32(0L,Z_NULL,0), data.bytes,
                                   (uInt)data.length);
    NSUInteger local = zip.length;
    struct __attribute__((packed)){uint32_t sig;uint16_t ver,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el;}
      lh = {0x04034b50,20,0,0,0,0,crc,(uint32_t)data.length,
            (uint32_t)data.length,(uint16_t)nameData.length,0};
    [zip appendBytes:&lh length:sizeof(lh)];
    [zip appendData:nameData];
    [zip appendData:data];
    [cds addObject:@[nameData, data, entry[2], @(crc), @(local)]];
   }
   NSUInteger cdOffset = zip.length;
   for (NSArray *cd in cds) {
    NSData *nameData = cd[0];
    NSData *data = cd[1];
    struct __attribute__((packed)){uint32_t sig;uint16_t vmade,vneed,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el,cl,disk;uint16_t iattr;uint32_t eattr,local;}
      c = {0x02014b50,(3<<8)|20,20,0,0,0,0,[cd[3] unsignedIntValue],
           (uint32_t)data.length,(uint32_t)data.length,
           (uint16_t)nameData.length,0,0,0,0,
           [cd[2] unsignedIntValue],[cd[4] unsignedIntValue]};
    [zip appendBytes:&c length:sizeof(c)];
    [zip appendData:nameData];
   }
   NSUInteger cdSize = zip.length - cdOffset;
   struct __attribute__((packed)){uint32_t sig;uint16_t disk,cddisk,entries,total;uint32_t size,offset;uint16_t comment;}
     eo = {0x06054b50,0,0,(uint16_t)cds.count,(uint16_t)cds.count,
           (uint32_t)cdSize,(uint32_t)cdOffset,0};
   [zip appendBytes:&eo length:sizeof(eo)];
   [zip writeToFile:path atomically:YES];
   LCUpdaterIPAInfo *regularInfo = LCUpdaterReadIPAInfo(path);
   CHECK(regularInfo!=nil);
   CHECK([regularInfo.bundleIdentifier isEqualToString:@"com.example.app"]);
  }
  // Overlapping local range: second entry's CD local
  // offset patched into the identity entry's bytes.
  {
   NSMutableData *zip = [MakeZip(@"Payload/Example.app/Info.plist", pd)
       mutableCopy];
   // Append a second entry by rebuilding is complex; patch
   // the single entry's CD local offset to point into its
   // own data instead: local header then fails name check
   // or the range check, either way nil. The two-entry
   // overlap is covered by construction below.
   uint8_t *bytes = zip.mutableBytes;
   NSUInteger cdAt = NSNotFound;
   for (NSUInteger i = 0; i + 4 <= zip.length; i++) {
    if (bytes[i]==0x50 && bytes[i+1]==0x4b &&
        bytes[i+2]==0x01 && bytes[i+3]==0x02) { cdAt = i; break; }
   }
   CHECK(cdAt != NSNotFound);
   if (cdAt != NSNotFound) {
    uint32_t intoData = 40; // inside name/data area
    memcpy(bytes + cdAt + 42, &intoData, 4);
    [zip writeToFile:path atomically:YES];
    CHECK(LCUpdaterReadIPAInfo(path)==nil);
   }
  }
  // Deep XML plist nesting is refused before parsing.
  {
   NSMutableString *xml = [NSMutableString stringWithString:
    @"<?xml version=\"1.0\"?><plist version=\"1.0\">"];
   for (int i = 0; i < 100; i++) {
    [xml appendString:@"<dict><key>a</key>"];
   }
   [xml appendString:@"<string>x</string>"];
   for (int i = 0; i < 100; i++) {
    [xml appendString:@"</dict>"];
   }
   [xml appendString:@"</plist>"];
   [MakeZip(@"Payload/Example.app/Info.plist",
            [xml dataUsingEncoding:NSUTF8StringEncoding])
       writeToFile:path atomically:YES];
   CHECK(LCUpdaterReadIPAInfo(path)==nil);
   // Shallow XML plist still reads.
   NSString *shallow = @"<?xml version=\"1.0\"?>"
    @"<plist version=\"1.0\"><dict>"
    @"<key>CFBundleIdentifier</key><string>com.example.app</string>"
    @"<key>CFBundleShortVersionString</key><string>2.3.4</string>"
    @"</dict></plist>";
   [MakeZip(@"Payload/Example.app/Info.plist",
            [shallow dataUsingEncoding:NSUTF8StringEncoding])
       writeToFile:path atomically:YES];
   CHECK(LCUpdaterReadIPAInfo(path)!=nil);
  }
 }

  // NFC/NFD app-name variant beside the exact entry.
  [MakeZipEntries(@[
    @[@"Payload/Caf\u00e9.app/Info.plist", pd, @0],
    @[@"Payload/Cafe\u0301.app/Info.plist", pd, @0],
   ]) writeToFile:path atomically:YES];
  CHECK(LCUpdaterReadIPAInfo(path)==nil);
  // Two-entry overlap: other entry's CD local offset
  // patched into the identity entry's local range.
  {
   NSMutableData *zip = [MakeZipEntries(@[
     @[@"Payload/Example.app/Info.plist", pd, @0],
     @[@"Payload/Example.app/other.bin",
       [@"abcd" dataUsingEncoding:NSUTF8StringEncoding], @0],
    ]) mutableCopy];
   uint8_t *bytes = zip.mutableBytes;
   NSUInteger cdCount = 0, secondCD = NSNotFound;
   for (NSUInteger i = 0; i + 4 <= zip.length; i++) {
    if (bytes[i]==0x50 && bytes[i+1]==0x4b &&
        bytes[i+2]==0x01 && bytes[i+3]==0x02) {
     if (++cdCount == 2) { secondCD = i; break; }
    }
   }
   CHECK(secondCD != NSNotFound);
   if (secondCD != NSNotFound) {
    uint32_t intoBest = 10;
    memcpy(bytes + secondCD + 42, &intoBest, 4);
    [zip writeToFile:path atomically:YES];
    CHECK(LCUpdaterReadIPAInfo(path)==nil);
   }
  }
 // m5 identity: build-as-version strict direction,
 // declared-empty strict, build-only declaration.
 {
  LCUpdaterIPAInfo *downgrade = [[LCUpdaterIPAInfo alloc] init];
  downgrade.bundleIdentifier = @"com.example.app";
  downgrade.version = @"1.0"; downgrade.buildVersion = @"45";
  // Declared "45" is the build; actual version downgrades
  // below installed 2.0: strict blocks, ordinary OK.
  CHECK(LCUpdaterIPAIdentityCheckWithInstalled(
      downgrade,@"com.example.app",@"45",nil,YES,@"2.0",@"44")
      ==LCUpdaterIPAIdentityBlocked);
  CHECK(LCUpdaterIPAIdentityCheckWithInstalled(
      downgrade,@"com.example.app",@"45",nil,NO,@"2.0",@"44")
      ==LCUpdaterIPAIdentityOK);
  // Unknown installed: strict cannot prove direction.
  CHECK(LCUpdaterIPAIdentityCheck(
      downgrade,@"com.example.app",@"45",nil,YES)
      ==LCUpdaterIPAIdentityWarning);
  LCUpdaterIPAInfo *upgrade = [[LCUpdaterIPAInfo alloc] init];
  upgrade.bundleIdentifier = @"com.example.app";
  upgrade.version = @"2.1"; upgrade.buildVersion = @"45";
  CHECK(LCUpdaterIPAIdentityCheckWithInstalled(
      upgrade,@"com.example.app",@"45",nil,YES,@"2.0",@"44")
      ==LCUpdaterIPAIdentityOK);
  // Nothing declared: strict warns, ordinary OK.
  CHECK(LCUpdaterIPAIdentityCheck(
      ident,@"com.example.app",nil,nil,YES)
      ==LCUpdaterIPAIdentityWarning);
  CHECK(LCUpdaterIPAIdentityCheck(
      ident,@"com.example.app",nil,nil,NO)
      ==LCUpdaterIPAIdentityOK);
  // Build-only declaration is verified.
  CHECK(LCUpdaterIPAIdentityCheck(
      ident,@"com.example.app",nil,@"45",YES)
      ==LCUpdaterIPAIdentityOK);
  CHECK(LCUpdaterIPAIdentityCheck(
      ident,@"com.example.app",nil,@"46",NO)
      ==LCUpdaterIPAIdentityWarning);
  CHECK(LCUpdaterIPAIdentityCheckWithInstalled(
      ident,@"com.example.app",nil,@"48",YES,@"1.2.3",@"47")
      ==LCUpdaterIPAIdentityBlocked);
  // Declared build, actual build missing: ordinary warns.
  LCUpdaterIPAInfo *noBuild = [[LCUpdaterIPAInfo alloc] init];
  noBuild.bundleIdentifier = @"com.example.app";
  noBuild.version = @"1.2.3";
  CHECK(LCUpdaterIPAIdentityCheck(
      noBuild,@"com.example.app",@"1.2.3",@"45",NO)
      ==LCUpdaterIPAIdentityWarning);
  CHECK(LCUpdaterIPAIdentityCheck(
      noBuild,@"com.example.app",@"1.2.3",@"45",YES)
      ==LCUpdaterIPAIdentityBlocked);
 }
 // Backslash-separated identity variant beside the exact
 // entry: extractors that treat '\\' as a separator land
 // it where the identity was read from.
 [MakeZipEntries(@[
   @[@"Payload/Example.app/Info.plist", pd, @0],
   @[@"Payload\\Example.app\\Info.plist", pd, @0],
  ]) writeToFile:path atomically:YES];
 CHECK(LCUpdaterReadIPAInfo(path)==nil);
 // Version-made-by: a DOS-host writer's high attribute
 // bits are not a Unix mode (fifo bits accepted), but a
 // symlink type is refused whatever the host claims.
 {
  NSMutableData *zip = [MakeZipEntries(@[
    @[@"Payload/Example.app/Info.plist", pd, @(0010644 << 16)],
   ]) mutableCopy];
  uint8_t *bytes = zip.mutableBytes;
  NSUInteger cdAt = NSNotFound;
  for (NSUInteger i = 0; i + 4 <= zip.length; i++) {
   if (bytes[i]==0x50 && bytes[i+1]==0x4b &&
       bytes[i+2]==0x01 && bytes[i+3]==0x02) { cdAt = i; break; }
  }
  CHECK(cdAt != NSNotFound);
  if (cdAt != NSNotFound) {
   uint16_t dosMadeBy = 20; // host 0
   memcpy(bytes + cdAt + 4, &dosMadeBy, 2);
   [zip writeToFile:path atomically:YES];
   CHECK(LCUpdaterReadIPAInfo(path)!=nil);
   uint32_t symlinkAttrs = 0120777 << 16;
   memcpy(bytes + cdAt + 38, &symlinkAttrs, 4);
   [zip writeToFile:path atomically:YES];
   CHECK(LCUpdaterReadIPAInfo(path)==nil);
  }
 }
 // Zip64: identity sizes/offset behind sentinels resolve
 // and read; another entry's zip64 compressed size that
 // reaches into the identity range rejects.
 {
  // Identity entry with zip64 CD extra (uncomp, comp,
  // local all sentinel, values in that order).
  NSMutableData *zip = [NSMutableData data];
  NSString *name = @"Payload/Example.app/Info.plist";
  NSData *nameData = [name dataUsingEncoding:NSUTF8StringEncoding];
  uint32_t crc = (uint32_t)crc32(crc32(0L,Z_NULL,0), pd.bytes,
                                 (uInt)pd.length);
  struct __attribute__((packed)){uint32_t sig;uint16_t ver,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el;}
    lh = {0x04034b50,45,0,0,0,0,crc,(uint32_t)pd.length,
          (uint32_t)pd.length,(uint16_t)nameData.length,0};
  [zip appendBytes:&lh length:sizeof(lh)];
  [zip appendData:nameData];
  [zip appendData:pd];
  NSUInteger cdOffset = zip.length;
  NSMutableData *extra = [NSMutableData data];
  uint16_t zip64ID = 0x0001, zip64Size = 24;
  uint64_t values[3] = {pd.length, pd.length, 0};
  [extra appendBytes:&zip64ID length:2];
  [extra appendBytes:&zip64Size length:2];
  [extra appendBytes:values length:sizeof(values)];
  struct __attribute__((packed)){uint32_t sig;uint16_t vmade,vneed,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el,cl,disk;uint16_t iattr;uint32_t eattr,local;}
    cd = {0x02014b50,(3<<8)|45,45,0,0,0,0,crc,0xFFFFFFFF,
          0xFFFFFFFF,(uint16_t)nameData.length,
          (uint16_t)extra.length,0,0,0,0,0xFFFFFFFF};
  [zip appendBytes:&cd length:sizeof(cd)];
  [zip appendData:nameData];
  [zip appendData:extra];
  NSUInteger cdSize = zip.length - cdOffset;
  struct __attribute__((packed)){uint32_t sig;uint16_t disk,cddisk,entries,total;uint32_t size,offset;uint16_t comment;}
    eo = {0x06054b50,0,0,1,1,(uint32_t)cdSize,
          (uint32_t)cdOffset,0};
  [zip appendBytes:&eo length:sizeof(eo)];
  [zip writeToFile:path atomically:YES];
  LCUpdaterIPAInfo *zip64Info = LCUpdaterReadIPAInfo(path);
  CHECK(zip64Info!=nil);
  CHECK([zip64Info.bundleIdentifier
      isEqualToString:@"com.example.app"]);
 }
 {
  // Other entry first; its CD compressed size is a zip64
  // sentinel resolving to a span covering the identity.
  NSMutableData *zip = [NSMutableData data];
  NSString *otherName = @"Payload/Example.app/other.bin";
  NSData *otherNameData =
      [otherName dataUsingEncoding:NSUTF8StringEncoding];
  NSData *otherData = [@"abcd" dataUsingEncoding:NSUTF8StringEncoding];
  uint32_t otherCRC = (uint32_t)crc32(
      crc32(0L,Z_NULL,0), otherData.bytes, (uInt)otherData.length);
  struct __attribute__((packed)){uint32_t sig;uint16_t ver,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el;}
    lh1 = {0x04034b50,45,0,0,0,0,otherCRC,4,4,
           (uint16_t)otherNameData.length,0};
  [zip appendBytes:&lh1 length:sizeof(lh1)];
  [zip appendData:otherNameData];
  [zip appendData:otherData];
  NSUInteger identityLocal = zip.length;
  NSString *name = @"Payload/Example.app/Info.plist";
  NSData *nameData = [name dataUsingEncoding:NSUTF8StringEncoding];
  uint32_t crc = (uint32_t)crc32(crc32(0L,Z_NULL,0), pd.bytes,
                                 (uInt)pd.length);
  struct __attribute__((packed)){uint32_t sig;uint16_t ver,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el;}
    lh2 = {0x04034b50,20,0,0,0,0,crc,(uint32_t)pd.length,
           (uint32_t)pd.length,(uint16_t)nameData.length,0};
  [zip appendBytes:&lh2 length:sizeof(lh2)];
  [zip appendData:nameData];
  [zip appendData:pd];
  NSUInteger cdOffset = zip.length;
  NSMutableData *extra = [NSMutableData data];
  uint16_t zip64ID = 0x0001, zip64Size = 8;
  uint64_t bigComp = 100000;
  [extra appendBytes:&zip64ID length:2];
  [extra appendBytes:&zip64Size length:2];
  [extra appendBytes:&bigComp length:8];
  struct __attribute__((packed)){uint32_t sig;uint16_t vmade,vneed,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el,cl,disk;uint16_t iattr;uint32_t eattr,local;}
    cd1 = {0x02014b50,(3<<8)|45,45,0,0,0,0,otherCRC,
           0xFFFFFFFF,4,(uint16_t)otherNameData.length,
           (uint16_t)extra.length,0,0,0,0,0};
  [zip appendBytes:&cd1 length:sizeof(cd1)];
  [zip appendData:otherNameData];
  [zip appendData:extra];
  struct __attribute__((packed)){uint32_t sig;uint16_t vmade,vneed,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el,cl,disk;uint16_t iattr;uint32_t eattr,local;}
    cd2 = {0x02014b50,(3<<8)|20,20,0,0,0,0,crc,
           (uint32_t)pd.length,(uint32_t)pd.length,
           (uint16_t)nameData.length,0,0,0,0,0,
           (uint32_t)identityLocal};
  [zip appendBytes:&cd2 length:sizeof(cd2)];
  [zip appendData:nameData];
  NSUInteger cdSize = zip.length - cdOffset;
  struct __attribute__((packed)){uint32_t sig;uint16_t disk,cddisk,entries,total;uint32_t size,offset;uint16_t comment;}
    eo = {0x06054b50,0,0,2,2,(uint32_t)cdSize,
          (uint32_t)cdOffset,0};
  [zip appendBytes:&eo length:sizeof(eo)];
  [zip writeToFile:path atomically:YES];
  CHECK(LCUpdaterReadIPAInfo(path)==nil);
 }
 // Other entry's local name tail overlapping the identity
 // local record: full-span check, not 30+comp minimum.
 {
  NSMutableData *zip = [NSMutableData dataWithLength:100];
  NSString *otherName =
      [@"Payload/Example.app/" stringByPaddingToLength:200
                                           withString:@"x"
                                      startingAtIndex:0];
  NSData *otherNameData =
      [otherName dataUsingEncoding:NSUTF8StringEncoding];
  struct __attribute__((packed)){uint32_t sig;uint16_t ver,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el;}
    lh1 = {0x04034b50,20,0,0,0,0,0,4,4,
           (uint16_t)otherNameData.length,0};
  [zip replaceBytesInRange:NSMakeRange(0, sizeof(lh1))
                 withBytes:&lh1 length:sizeof(lh1)];
  // Identity local record starts at 100, inside the other
  // entry's 200-byte local name.
  NSString *name = @"Payload/Example.app/Info.plist";
  NSData *nameData = [name dataUsingEncoding:NSUTF8StringEncoding];
  uint32_t crc = (uint32_t)crc32(crc32(0L,Z_NULL,0), pd.bytes,
                                 (uInt)pd.length);
  struct __attribute__((packed)){uint32_t sig;uint16_t ver,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el;}
    lh2 = {0x04034b50,20,0,0,0,0,crc,(uint32_t)pd.length,
           (uint32_t)pd.length,(uint16_t)nameData.length,0};
  [zip appendBytes:&lh2 length:sizeof(lh2)];
  [zip appendData:nameData];
  [zip appendData:pd];
  NSUInteger cdOffset = zip.length;
  struct __attribute__((packed)){uint32_t sig;uint16_t vmade,vneed,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el,cl,disk;uint16_t iattr;uint32_t eattr,local;}
    cd1 = {0x02014b50,(3<<8)|20,20,0,0,0,0,0,4,4,
           (uint16_t)otherNameData.length,0,0,0,0,0,0};
  [zip appendBytes:&cd1 length:sizeof(cd1)];
  [zip appendData:otherNameData];
  struct __attribute__((packed)){uint32_t sig;uint16_t vmade,vneed,flags,method,time,date;uint32_t crc,comp,uncomp;uint16_t nl,el,cl,disk;uint16_t iattr;uint32_t eattr,local;}
    cd2 = {0x02014b50,(3<<8)|20,20,0,0,0,0,crc,
           (uint32_t)pd.length,(uint32_t)pd.length,
           (uint16_t)nameData.length,0,0,0,0,0,100};
  [zip appendBytes:&cd2 length:sizeof(cd2)];
  [zip appendData:nameData];
  NSUInteger cdSize = zip.length - cdOffset;
  struct __attribute__((packed)){uint32_t sig;uint16_t disk,cddisk,entries,total;uint32_t size,offset;uint16_t comment;}
    eo = {0x06054b50,0,0,2,2,(uint32_t)cdSize,
          (uint32_t)cdOffset,0};
  [zip appendBytes:&eo length:sizeof(eo)];
  [zip writeToFile:path atomically:YES];
  CHECK(LCUpdaterReadIPAInfo(path)==nil);
 }

 // Descriptor-flagged entry packed before the plist reads fine.
 for (NSNumber *withSig in @[@YES, @NO]) {
  [MakeZipDescriptorBeforePlist(pd, withSig.boolValue)
      writeToFile:path atomically:YES];
  LCUpdaterIPAInfo *descInfo = LCUpdaterReadIPAInfo(path);
  CHECK(descInfo != nil);
  CHECK([descInfo.bundleIdentifier
      isEqualToString:@"com.example.app"]);
 }
 // Symlink leaf is refused (O_NOFOLLOW), matching the
 // structural check and content hash.
 [MakeZip(@"Payload/Example.app/Info.plist",pd) writeToFile:path atomically:YES];
 NSString *linkPath=[path stringByAppendingString:@".link"];
 [[NSFileManager defaultManager] createSymbolicLinkAtPath:linkPath withDestinationPath:path error:nil];
 CHECK(LCUpdaterReadIPAInfo(path)!=nil);
 CHECK(LCUpdaterReadIPAInfo(linkPath)==nil);
 [[NSFileManager defaultManager] removeItemAtPath:linkPath error:nil];
 [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
 if(fails){NSLog(@"%d failures",fails);return 1;}
 NSLog(@"speed/ipa tests passed");return 0;
}}
