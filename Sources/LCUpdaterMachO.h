// LCAppUpdater — strict Mach-O dylib and code-signature validation.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// YES when `data` is a thin arm64 MH_DYLIB or a fat binary whose
/// every arm64 slice is an in-bounds arm64 MH_DYLIB (a second,
/// broken or MH_EXECUTE arm64 slice is not hidden by a valid
/// first one; duplicate arm64 cpusubtypes are ambiguous and
/// rejected). Arm64 Mach-O is little-endian: a big-endian
/// (MH_CIGAM_64) header is not loadable and returns NO, as do
/// unknown arm64 cpusubtypes and load commands whose section,
/// linkedit-data, dyld-info, encryption, note, or string ranges
/// run outside the slice. HTML/JSON and other Mach-O types
/// return NO.
BOOL LCUpdaterDataIsMachODylib(NSData *data);

/// Insert @executable_path/../../Tweaks and @loader_path
/// LC_RPATH commands (8-aligned cmdsize, deduplicated,
/// zero header pad required) into every arm64 slice of
/// the dylib at `path`, in place on the same inode.
/// Replaces LiveContainer's LCPatchAddRPath, whose
/// 44/28-byte commands are only 4-aligned. YES when the
/// rpaths are present afterwards (patched or already
/// there); NO when the file is not a patchable Mach-O,
/// has no header pad, or its header bytes changed under
/// the patcher between reading and writing (a concurrent
/// writer's header is never overwritten with the stale
/// copy read earlier; all slices are re-checked before
/// any is written). On NO the file is untouched apart
/// from a best-effort restore if a write itself failed
/// partway.
BOOL LCUpdaterPatchRPathsAtPath(NSString *path);

/// Per-arm64-slice identity of a thin or fat MH_DYLIB buffer,
/// for post-signing provenance: LC_UUID and the signed code
/// range are per slice, so a fat dylib must be compared slice
/// by slice, never by parsing the fat header as a thin one.
/// `codeLimit`/`signatureOffset`/`signatureSize` are
/// slice-relative; the signed content range in the buffer is
/// [sliceOffset, sliceOffset + codeLimit). All three are 0
/// when the slice carries no LC_CODE_SIGNATURE. `cpusubtype`
/// is the raw header value (capability bits included).
typedef struct {
    uint64_t sliceOffset;
    uint64_t sliceSize;
    uint32_t cputype;
    uint32_t cpusubtype;
    uint8_t uuid[16];
    BOOL hasUUID;
    uint32_t signatureOffset;
    uint32_t signatureSize;
    uint64_t codeLimit;
} LCUpdaterMachOSliceInfo;

/// Fill `outInfos` with one entry per arm64 slice of a thin or
/// fat MH_DYLIB buffer (fat order preserved) and return the
/// count. Returns 0 when the buffer is not a well-formed
/// arm64 dylib (same structural rules as
/// LCUpdaterDataIsMachODylib), when a slice has duplicate
/// LC_UUID/LC_CODE_SIGNATURE commands, when a present
/// signature's SuperBlob has no primary CodeDirectory or its
/// CodeDirectories disagree on codeLimit, or when `maxCount`
/// is too small. Page hashes are not verified here; pair with
/// LCUpdaterFileDescriptorHasValidDylibCodeSignature for that.
FOUNDATION_EXPORT NSUInteger LCUpdaterMachOArm64SliceInfos(
    NSData *data,
    LCUpdaterMachOSliceInfo * _Nullable outInfos,
    NSUInteger maxCount);

/// LC_RPATH strings per arm64 slice, in the same order as
/// LCUpdaterMachOArm64SliceInfos: an array of arrays of
/// NSString, each string bounded by its command size (never
/// read past the command or the buffer). Nil when the buffer
/// is not a well-formed arm64 dylib or an rpath string is
/// empty, unterminated within its command, or not UTF-8.
NSArray<NSArray<NSString *> *> * _Nullable
LCUpdaterMachOArm64SliceRPaths(NSData *data);

/// YES when `signedData` is `stagedData` after code signing
/// and nothing else: same container (thin/fat), same slice
/// sequence, and per arm64 slice the same LC_UUID, the same
/// load commands except an added/rewritten
/// LC_CODE_SIGNATURE and the __LINKEDIT segment's
/// vmsize/filesize (either direction, as long as the signed
/// segment covers the blob), and byte-identical content
/// from the end of the load commands up to the signature
/// blob, allowing only zero alignment padding around the
/// blob and zero padding after it; a staged nonzero tail
/// past the signed blob offset is not silently truncated,
/// and an added signature command may not land on
/// referenced data (zero-filled data starting exactly at
/// the staged commandsEnd included). A non-arm64 slice is
/// either byte-identical (signer signed only arm64) or,
/// when it is a 64-bit little-endian slice the signer also
/// signed, judged by the same rules except a missing
/// LC_UUID does not reject (present on both sides, the
/// UUIDs must match); a signed 32-bit/big-endian slice
/// (armv7) is refused. Fat bytes outside the slices (arch
/// table to first slice, between slices, after the last)
/// must be zero in both buffers. This is the content
/// binding LC_UUID alone cannot give: a swapped-in dylib
/// copying the staged UUID but carrying different code,
/// rpaths, or load commands returns NO. Both buffers must
/// be well-formed arm64 dylibs and every arm64 slice of
/// the signed one must carry a signature with a primary
/// CodeDirectory. Page-hash verification stays with
/// LCUpdaterFileDescriptorHasValidDylibCodeSignature; call
/// both before deleting any rollback.
BOOL LCUpdaterMachOSignedContentMatchesStaged(NSData *stagedData,
                                              NSData *signedData);

typedef struct {
    uint64_t sliceOffset;
    uint32_t signatureOffset;
    uint32_t signatureSize;
} LCUpdaterMachOCodeSignature;

/// Parse code-signature locations from the arm64 slices of a thin or fat
/// Mach-O buffer. Returns the number of arm64 slices written (1 or more), or
/// 0 when the buffer is malformed, has no arm64 slice, has no signature
/// command, or has a signature command whose range is out of bounds.
FOUNDATION_EXPORT NSUInteger LCUpdaterFindArm64CodeSignatures(
    NSData *data,
    LCUpdaterMachOCodeSignature * _Nullable outSignatures,
    NSUInteger maxCount);

/// YES when `path` is a regular, non-symlink signed arm64 Mach-O executable
/// (MH_EXECUTE, thin or fat) whose embedded signature is accepted by the
/// kernel through the same file descriptor AND whose code pages hash-match
/// every CodeDirectory in the signature. Kernel attachment
/// (F_ADDFILESIGS_RETURN + F_CHECK_LV, mirroring LiveContainer's
/// `checkCodeSignature`) alone does not validate page hashes — the kernel
/// checks them lazily on page fault — so a tampered or partially re-signed
/// executable would pass attachment and only be SIGKILLed at launch. The
/// user-space page-hash verification, the requirement that CodeDirectory
/// coverage reach the signature blob, and the kernel coverage write-back
/// check together keep a signing error, a corrupted executable,
/// or a non-executable Mach-O from being mistaken for a successful install.
/// A symlinked final path, directories, non-arm64 files, dylibs, malformed
/// signature commands, and invalid signatures return NO.
BOOL LCUpdaterFileHasValidCodeSignature(NSString *path);

/// YES when `path` is a regular, non-symlink signed arm64 Mach-O dylib
/// (MH_DYLIB, thin or fat, at most the dylib size ceiling) whose every
/// arm64 slice has in-bounds segment/section/linkedit-data/
/// dyld-info/encryption/note/string ranges, exactly one
/// in-bounds LC_CODE_SIGNATURE, and CodeDirectory page hashes matching
/// the bytes on disk. This is the post-signing gate for a replaced
/// tweak: the signer's success callback alone does not prove the
/// signature blob landed intact, and deleting the rollback on header
/// checks alone would strand a dylib dyld rejects at load. Unlike the
/// executable validator it does not ask the kernel to attach the
/// signature or evaluate Library Validation: LiveContainer signs
/// tweaks with the user's own (or an ad-hoc) identity, which LV may
/// reject even though the dylib loads in the host, so certificate
/// trust stays the signer's domain. What this proves is narrower and
/// deterministic: a signature exists and the pages on disk are the
/// pages it describes. A revoked/expired certificate is not detected.
BOOL LCUpdaterFileHasValidDylibCodeSignature(NSString *path);

/// Same dylib signature validation on an already-open
/// descriptor (not closed). Lets a caller that opened the
/// file relative to a bound parent directory fd validate
/// exactly that inode instead of re-resolving a path a
/// signer may have replaced (temp file + rename changes
/// the inode under the same name).
BOOL LCUpdaterFileDescriptorHasValidDylibCodeSignature(int fd);

/// Validate the actual main executable of an installed app bundle found
/// directly under `applicationsRoot`. The trusted root is canonicalized; the
/// `.app` entry and executable are opened with O_NOFOLLOW relative to verified
/// directory descriptors, the executable must be a regular file whose
/// canonical path remains inside the canonical bundle root, and its signed
/// arm64 MH_EXECUTE slice must pass the same kernel-attachment and
/// page-hash verification as LCUpdaterFileHasValidCodeSignature.
/// Symlinked bundles or ancestors below the root,
/// symlinked/path-escaping executables, and signed non-executables all
/// return NO. This is independent of LCUpdaterDataIsMachODylib, which
/// remains the validator for downloaded tweak dylibs.
FOUNDATION_EXPORT BOOL LCUpdaterBundleMainExecutableIsValid(
    NSString * _Nullable applicationsRoot,
    NSString * _Nullable bundleName,
    NSString * _Nullable executableName);

/// Same validation using an already-open, no-follow bundle directory
/// descriptor. The caller must have opened the descriptor relative to a
/// validated applications root. The descriptor is not closed.
FOUNDATION_EXPORT BOOL LCUpdaterBundleMainExecutableIsValidAtDirectoryFD(
    int bundleDirectoryFD,
    NSString * _Nullable executableName);

NS_ASSUME_NONNULL_END
