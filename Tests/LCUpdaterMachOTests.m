// LCAppUpdater — macOS tests for strict Mach-O dylib validation.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterMachO.h"
#import <string.h>

static const uint32_t kMHMagic64 = 0xfeedfacf;
static const uint32_t kFatMagic = 0xcafebabe;
static const uint32_t kCPUTypeARM64 = 0x0100000c;
static const uint32_t kCPUTypeX8664 = 0x01000007;
static const uint32_t kMHDylib = 6;
static const uint32_t kMHExecutable = 2;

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

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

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
    return failures == 0 ? 0 : 1;
}
