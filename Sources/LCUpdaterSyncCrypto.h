// LCAppUpdater — cloud-sync envelope encryption (issue #35).
// AES-256-CBC + HMAC-SHA256 (Encrypt-then-MAC), PBKDF2-HMAC-SHA256,
// public CommonCrypto only. Foundation only, host-testable.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Envelope format version written by this implementation.
extern const NSInteger LCUpdaterSyncEnvelopeVersion;
/// PBKDF2 iteration count for newly written envelopes.
extern const NSUInteger LCUpdaterSyncDefaultPBKDF2Iterations;
/// Accepted iteration range on both write and read. The bounds are
/// validated before any key derivation, so a hostile envelope can
/// neither weaken the KDF nor make decryption arbitrarily expensive.
extern const NSUInteger LCUpdaterSyncMinPBKDF2Iterations;
extern const NSUInteger LCUpdaterSyncMaxPBKDF2Iterations;
/// Largest plaintext accepted for encryption / decryption (4 MiB).
extern const NSUInteger LCUpdaterSyncMaxPlaintextLength;

extern NSString *const LCUpdaterSyncCryptoErrorDomain;

typedef NS_ENUM(NSInteger, LCUpdaterSyncCryptoError) {
    LCUpdaterSyncCryptoErrorInvalidArgument = 1,
    LCUpdaterSyncCryptoErrorWeakPassword,
    LCUpdaterSyncCryptoErrorInvalidEnvelope,
    LCUpdaterSyncCryptoErrorUnsupportedVersion,
    LCUpdaterSyncCryptoErrorInvalidIterations,
    /// MAC verification failed: wrong password or tampered envelope.
    /// Deliberately indistinguishable.
    LCUpdaterSyncCryptoErrorAuthenticationFailed,
    LCUpdaterSyncCryptoErrorPayloadTooLarge,
    LCUpdaterSyncCryptoErrorCryptoFailure,
};

typedef NS_OPTIONS(NSUInteger, LCUpdaterSyncPasswordIssue) {
    LCUpdaterSyncPasswordIssueNone = 0,
    /// Shorter than 12 characters.
    LCUpdaterSyncPasswordIssueTooShort = 1 << 0,
    /// 12-15 characters but fewer than 3 of lower/upper/digit/symbol.
    LCUpdaterSyncPasswordIssueInsufficientClasses = 1 << 1,
    LCUpdaterSyncPasswordIssuePureDigits = 1 << 2,
    /// Ascending/descending alphanumeric or keyboard run of 4+.
    LCUpdaterSyncPasswordIssueSequence = 1 << 3,
    /// Same character 4+ times in a row, or a repeated unit.
    LCUpdaterSyncPasswordIssueRepeated = 1 << 4,
    LCUpdaterSyncPasswordIssueCommonPassword = 1 << 5,
    /// Longer than 1024 characters (rejected before key derivation).
    LCUpdaterSyncPasswordIssueTooLong = 1 << 6,
    /// No UTF-8 form (unpaired surrogate); can never derive a key.
    LCUpdaterSyncPasswordIssueInvalidCharacters = 1 << 7,
};

/// Result of assessing a candidate sync password.
@interface LCUpdaterSyncPasswordAssessment : NSObject
/// 0-100. Acceptable passwords score at least 50, rejected at most 49.
@property (nonatomic, readonly) NSInteger score;
@property (nonatomic, readonly) LCUpdaterSyncPasswordIssue issues;
/// Stable machine-readable issue codes, e.g. @"tooShort",
/// @"insufficientClasses", @"pureDigits", @"sequence",
/// @"repeated", @"commonPassword", @"tooLong",
/// @"invalidCharacters". UI localizes these.
@property (nonatomic, readonly) NSArray<NSString *> *issueCodes;
/// YES when the password may be used for a new envelope:
/// (>= 12 characters with 3 of 4 classes) or >= 16 characters,
/// and no pure-digit / sequence / repeat / common-password issue.
@property (nonatomic, readonly, getter=isAcceptable) BOOL acceptable;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

LCUpdaterSyncPasswordAssessment *LCUpdaterSyncAssessPassword(NSString *_Nullable password);

/// Canonical (NFC) form of a sync password, or nil when the
/// password has no UTF-8 form. Assessment, encryption and
/// LCUpdaterSyncDeriveKeyData all use this form, so the same
/// password typed with composed vs decomposed accents derives
/// the same key on every device. Decryption additionally tries
/// the exact typed form, so envelopes written before
/// normalization under a decomposed password still open.
NSString *_Nullable LCUpdaterSyncNormalizedPassword(NSString *_Nullable password);

/// Encrypts `plaintext` into a JSON-compatible envelope dictionary:
///   { v: 1, kdf: "PBKDF2-HMAC-SHA256", iter: 600000,
///     salt: <base64 16 bytes>, iv: <base64 16 bytes>,
///     data: <base64 ciphertext>, mac: <base64 32 bytes>,
///     updatedAt: <epoch seconds>, device: <string> }
/// A fresh random salt and IV are generated per call. 64 bytes are
/// derived with PBKDF2-HMAC-SHA256 and split into independent
/// encryption and MAC keys. The MAC covers every header field
/// (v, kdf, iter, salt, iv, updatedAt, device) and the ciphertext,
/// length-prefixed so field boundaries cannot be shifted.
/// The password must satisfy LCUpdaterSyncAssessPassword.
NSDictionary<NSString *, id> *_Nullable LCUpdaterSyncEncryptData(
    NSData *plaintext, NSString *password, NSString *device, NSDate *updatedAt,
    NSError *_Nullable *_Nullable error);

/// As above with an explicit iteration count (validated against
/// LCUpdaterSyncMin/MaxPBKDF2Iterations). Exists for tests and for
/// a future iteration-count bump; production callers should use
/// LCUpdaterSyncEncryptData.
NSDictionary<NSString *, id> *_Nullable LCUpdaterSyncEncryptDataWithIterations(
    NSData *plaintext, NSString *password, NSString *device, NSDate *updatedAt,
    NSUInteger iterations, NSError *_Nullable *_Nullable error);

/// Structural validation only (exact key set, types, base64,
/// lengths, iteration bounds). Does not need the password and does
/// not verify the MAC.
BOOL LCUpdaterSyncValidateEnvelope(NSDictionary<NSString *, id> *_Nullable envelope,
                                   NSError *_Nullable *_Nullable error);

/// Verifies the MAC in constant time before decrypting; on any
/// mismatch returns nil with LCUpdaterSyncCryptoErrorAuthenticationFailed
/// and never touches the cipher. Password strength is not enforced
/// here, so envelopes written under older rules stay readable.
NSData *_Nullable LCUpdaterSyncDecryptEnvelope(NSDictionary<NSString *, id> *envelope,
                                               NSString *password,
                                               NSError *_Nullable *_Nullable error);

#pragma mark - Key-based API (cached-key sync engine)

/// Derives the 64-byte key material (32-byte encryption key +
/// 32-byte MAC key) for `password` under `salt` (16 bytes) and
/// `iterations` (validated against the accepted range). Password
/// strength is NOT enforced here: callers setting a new password
/// must check LCUpdaterSyncAssessPassword first, while callers
/// opening an existing envelope must accept whatever password
/// created it. The returned data is key material — store it only
/// in the Keychain or memory, never in UserDefaults or logs.
NSData *_Nullable LCUpdaterSyncDeriveKeyData(NSString *password, NSData *salt,
                                             NSUInteger iterations,
                                             NSError *_Nullable *_Nullable error);

/// As above, but derives from the exact typed password with no
/// Unicode normalization. Only for opening an envelope that may
/// predate normalization; new envelopes must use the normalized
/// derivation so composed/decomposed input converges.
NSData *_Nullable LCUpdaterSyncDeriveKeyDataExact(NSString *password, NSData *salt,
                                                  NSUInteger iterations,
                                                  NSError *_Nullable *_Nullable error);

/// Encrypts with previously derived 64-byte `keyData`, reusing the
/// `salt` (16 bytes) and `iterations` the key was derived under, so
/// a cached key stays valid across pushes. Only the IV is fresh.
/// The envelope and MAC are identical in form to the password API.
NSDictionary<NSString *, id> *_Nullable LCUpdaterSyncEncryptDataWithKeyData(
    NSData *plaintext, NSData *keyData, NSData *salt, NSUInteger iterations,
    NSString *device, NSDate *updatedAt, NSError *_Nullable *_Nullable error);

/// Decrypts with previously derived 64-byte `keyData`. The envelope
/// must carry exactly the `salt` and `iterations` the key was
/// derived under; a mismatch (the envelope was re-keyed elsewhere)
/// fails as LCUpdaterSyncCryptoErrorAuthenticationFailed, exactly
/// like a wrong password. MAC verification and constant-time
/// comparison match the password API.
NSData *_Nullable LCUpdaterSyncDecryptEnvelopeWithKeyData(
    NSDictionary<NSString *, id> *envelope, NSData *keyData, NSData *salt,
    NSUInteger iterations, NSError *_Nullable *_Nullable error);

NS_ASSUME_NONNULL_END
