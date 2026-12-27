#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterDownloadSpeedPolicy.h"
#import "LCUpdaterIPAInfo.h"
#include <math.h>
#import <zlib.h>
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
 // Ordinary install: bundle mismatch (incl. synthetic encrypted-
 // source IDs) warns, never blocks; strict rollback/backup blocks.
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.other.app",@"1.2.3",nil,NO)==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.other.app",@"1.2.3",nil,YES)==LCUpdaterIPAIdentityBlocked);
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.linkstore.app51346.51346",@"25.0.0",nil,NO)==LCUpdaterIPAIdentityWarning);
 CHECK(LCUpdaterIPAIdentityCheck(ident,@"com.linkstore.app51346.51346",@"25.0.0",nil,YES)==LCUpdaterIPAIdentityBlocked);
 // Declared size mismatch alone warns (never rejects); invalid
 // declarations and exact sizes do not warn.
 CHECK(LCUpdaterDeclaredSizeMismatch(@171000000,179000000)==YES);
 CHECK(LCUpdaterDeclaredSizeMismatch(@179000000,179000000)==NO);
 CHECK(LCUpdaterDeclaredSizeMismatch(nil,179000000)==NO);
 CHECK(LCUpdaterDeclaredSizeMismatch(@0,179000000)==NO);
 CHECK(LCUpdaterDeclaredSizeMismatch(@171.5,179000000)==NO);
 CHECK(LCUpdaterDeclaredSizeMismatch(@171000000,0)==NO);
 // Tag != actual version/build warns and may proceed even
 // strict (backup/rollback); bundle mismatch/unreadable block.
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
 // Build-only direction: declared build newer than installed,
 // actual build older, blocks; actual build newer warns.
 LCUpdaterIPAInfo *buildOlder=[[LCUpdaterIPAInfo alloc]init];
 buildOlder.bundleIdentifier=@"com.example.app"; buildOlder.version=@"1.2.3"; buildOlder.buildVersion=@"44";
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(buildOlder,@"com.example.app",@"1.2.3",@"46",YES,@"1.2.3",@"45")==LCUpdaterIPAIdentityBlocked);
 LCUpdaterIPAInfo *buildNewer=[[LCUpdaterIPAInfo alloc]init];
 buildNewer.bundleIdentifier=@"com.example.app"; buildNewer.version=@"1.2.3"; buildNewer.buildVersion=@"47";
 CHECK(LCUpdaterIPAIdentityCheckWithInstalled(buildNewer,@"com.example.app",@"1.2.3",@"46",YES,@"1.2.3",@"45")==LCUpdaterIPAIdentityWarning);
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
