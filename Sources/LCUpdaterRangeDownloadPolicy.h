// LCAppUpdater — multi-threaded Range download policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Idea borrowed from LC-SanHeYi's multi-thread download; this is an
// independent implementation. A large IPA is fetched as fixed-size
// byte ranges over a few parallel connections when the server proves
// it honours Range (a 1-byte probe answered 206 with a parseable
// Content-Range). Anything else — toggle off, small or unknown
// declared size, probe answered 200/4xx/error, ranges rejected
// mid-download — falls back to the existing single-connection
// download task, so this can only ever speed a download up, never
// make one fail that would otherwise have succeeded. All decisions
// live here so they are host-testable
// (Tests/LCUpdaterRangeDownloadPolicyTests.m); the engine in
// LCUpdaterAppDownloads.m only executes them.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Stored as an NSNumber BOOL in UserDefaults. Missing/invalid =
/// enabled (the default): the probe/fallback rules below keep the
/// single-connection path as the safety net, and Settings offers
/// the toggle for servers that dislike parallel ranges.
FOUNDATION_EXPORT NSString * const LCUpdaterMultiThreadDownloadDefaultsKey;

/// Declared size at/above which a download is worth probing for
/// ranges. Below this the single connection finishes before
/// parallelism pays for its extra requests.
FOUNDATION_EXTERN const int64_t LCUpdaterRangeDownloadMinBytes;
/// Fixed chunk size. Workers pull the next chunk when free, so a
/// slow connection holds up at most one chunk, not a quarter of
/// the file.
FOUNDATION_EXTERN const int64_t LCUpdaterRangeDownloadChunkBytes;
/// Parallel chunk connections per download.
FOUNDATION_EXTERN const NSUInteger LCUpdaterRangeDownloadMaxConnections;
/// Retries per chunk on a transient (network / 5xx) failure before
/// the download falls back to single-connection.
FOUNDATION_EXTERN const NSUInteger LCUpdaterRangeDownloadMaxChunkRetries;
/// Absolute ceiling for a range plan (hostile/corrupt totals
/// above this produce an empty plan, never an allocation).
FOUNDATION_EXTERN const int64_t LCUpdaterRangeDownloadMaxBytes;

/// Resolve a stored toggle value: an NSNumber's BOOL, anything
/// else (missing, wrong type from a hand-edited backup) = enabled.
BOOL LCUpdaterMultiThreadEnabledFromStoredValue(id _Nullable stored);
/// Effective toggle from UserDefaults (default ON, see above).
BOOL LCUpdaterMultiThreadDownloadEnabled(void);
/// Store the Settings toggle.
void LCUpdaterSetMultiThreadDownloadEnabled(BOOL enabled);

/// One planned byte range: [offset, offset+length).
@interface LCUpdaterRangeChunk : NSObject
@property (nonatomic, assign) int64_t offset;
@property (nonatomic, assign) int64_t length;
+ (instancetype)chunkWithOffset:(int64_t)offset length:(int64_t)length;
/// "bytes=<offset>-<offset+length-1>" request header value.
- (NSString *)rangeHeaderValue;
@end

/// Whether a fresh download should probe for range support at all:
/// toggle on and a declared size at/above the threshold. Unknown
/// size never probes — there is no evidence the file is large, and
/// the probe itself can consume one-time download links.
BOOL LCUpdaterRangeDownloadShouldProbe(BOOL featureEnabled,
                                       int64_t declaredBytes);

/// Chunk plan for a proven total: fixed-size chunks covering
/// [0, total) exactly, last chunk short. Empty when total is not
/// positive or below the threshold (the caller then downloads
/// single-connection; a probe that reveals a small file is not an
/// error).
NSArray<LCUpdaterRangeChunk *> *LCUpdaterRangeDownloadPlan(int64_t totalBytes);

/// Case-insensitive response-header lookup over an
/// NSHTTPURLResponse allHeaderFields dictionary. Header
/// names are case-insensitive (RFC 9110) and the casing
/// preserved in allHeaderFields is whatever the server /
/// CDN sent — "Content-range", "ETAG" and "Last-modified"
/// are all legal spellings a canonical-or-lowercase check
/// misses, which silently disabled ranges (probe) or
/// failed validator matching (chunks). An exact-case key
/// wins; otherwise the first case-insensitive match in
/// sorted-key order, so duplicate spellings resolve
/// deterministically. Non-string values are ignored;
/// nil headers/name or no match returns nil.
NSString *_Nullable LCUpdaterRangeHeaderValue(
    NSDictionary *_Nullable headers,
    NSString *_Nullable name);

/// Parse a Content-Range header ("bytes <start>-<end>/<total>",
/// total may be "*"). Returns NO on anything malformed; outputs
/// are only written on success. outTotal is -1 for "*".
BOOL LCUpdaterParseContentRange(NSString * _Nullable header,
                                int64_t * _Nullable outStart,
                                int64_t * _Nullable outEnd,
                                int64_t * _Nullable outTotal);

/// What a probe response means.
typedef NS_ENUM(NSInteger, LCUpdaterRangeProbeDecision) {
    /// 206 with Content-Range "bytes 0-0/<total>", total at/above
    /// the threshold: download in parallel chunks.
    LCUpdaterRangeProbeUseRanges = 0,
    /// Anything else (200 = ranges ignored, 4xx/5xx, malformed
    /// header, small total): use the single-connection path,
    /// which surfaces any real HTTP error itself.
    LCUpdaterRangeProbeUseSingle,
};
LCUpdaterRangeProbeDecision LCUpdaterRangeProbeDecide(
    NSInteger statusCode,
    NSString * _Nullable contentRangeHeader,
    int64_t * _Nullable outTotalBytes);

/// Validate a chunk response before its body is written at the
/// chunk offset: status 206 and Content-Range exactly the
/// requested range of the proven total. A 200 here means the
/// server stopped honouring ranges (or the resource changed
/// under If-Range) — the body is the whole file and must never
/// be written at an offset.
/// Whether an ETag is weak (`W/"..."`). A weak ETag only
/// promises semantic equivalence, not byte identity, so it can
/// never prove spliced chunks are one version; nor is it a
/// legal If-Range validator. It must not be the sole validator
/// for the range path.
BOOL LCUpdaterRangeETagIsWeak(NSString *_Nullable eTag);
/// The ETag usable as a range validator: the trimmed value when
/// strong, nil when weak/empty/missing. Callers store/send only
/// this form, so a weak ETag behaves as no ETag (Last-Modified
/// may still validate; neither means single-connection).
NSString *_Nullable LCUpdaterRangeUsableETag(
    NSString *_Nullable eTag);

/// Whether a chunk response provably carries the same resource
/// version the probe measured. Chunks are spliced into one
/// file, so without a validator a resource replaced mid-download
/// (same total, different bytes) would assemble a corrupt mix
/// of two versions. Only a strong ETag proves it: the probe
/// must have captured one and the chunk response must repeat
/// it exactly. Last-Modified never authorizes splicing (one-
/// second granularity, often unmoved on replacement), and a
/// weak ETag is no ETag. Callers gate the whole range path
/// on this: no strong probe ETag means single-connection, a
/// mismatching chunk means fall back.
BOOL LCUpdaterRangeValidatorsMatch(NSString *_Nullable probeETag,
                                   NSString *_Nullable probeLastModified,
                                   NSString *_Nullable chunkETag,
                                   NSString *_Nullable chunkLastModified);

/// Whether a Content-Encoding header value means the body
/// bytes are the resource bytes (absent/empty, or only
/// "identity" codings). Range requests ask for identity
/// encoding; a server/CDN answering gzip anyway would have
/// its compressed bytes written at chunk offsets
/// (route-A part2 m7), so probe/chunk validation requires
/// this to hold.
BOOL LCUpdaterRangeContentEncodingIsIdentity(
    NSString *_Nullable contentEncodingHeader);

BOOL LCUpdaterRangeChunkResponseValid(NSInteger statusCode,
                                      NSString * _Nullable contentRangeHeader,
                                      LCUpdaterRangeChunk *chunk,
                                      int64_t totalBytes);

/// What a failed chunk attempt means.
typedef NS_ENUM(NSInteger, LCUpdaterRangeChunkFailureAction) {
    /// Transient failure with retries left: re-request the chunk.
    LCUpdaterRangeChunkRetry = 0,
    /// The server will not serve ranges (200/403/416 or a
    /// Content-Range that does not match): abandon parallel mode
    /// and restart this download single-connection. Never a
    /// download failure by itself.
    LCUpdaterRangeChunkFallBackToSingle,
    /// Reserved: retries exhausted on a transient failure
    /// currently falls back to single-connection instead
    /// (LCUpdaterRangeChunkFallBackToSingle), which surfaces
    /// the real error itself if it also fails.
    LCUpdaterRangeChunkFailDownload,
};
/// `statusCode` is the HTTP status when a response arrived, else
/// 0 for a transport error. `responseValid` is the result of
/// LCUpdaterRangeChunkResponseValid for that response (NO when no
/// response arrived). `attemptsSoFar` counts this failure.
LCUpdaterRangeChunkFailureAction LCUpdaterRangeChunkFailureDecide(
    NSInteger statusCode,
    BOOL responseValid,
    NSUInteger attemptsSoFar);

/// Strict persisted integer: an NSNumber (never BOOL, never a
/// numeric string) whose value is finite and integral.
/// 2.5 / "2.5" / -0.5 must not truncate into chunk 2 / 0 —
/// a truncated index counts a chunk complete whose bytes are
/// still the preallocated zeros, and the assembled file then
/// "finishes" with a hole. Returns NO (out untouched) on any
/// other shape.
BOOL LCUpdaterRangeStrictInteger(id _Nullable value,
                                 int64_t * _Nullable outValue);

/// Validate a persisted completed-chunk list against the plan:
/// an array of strict integers, each in [0, planCount), no
/// duplicates (2 and 2.0 are the same index; 2.5 is neither).
/// Nil on any malformed entry — the caller drops the whole
/// resume record rather than trusting a partial list.
NSSet<NSNumber *> *_Nullable LCUpdaterRangeCompletedChunkIndices(
    id _Nullable raw, NSUInteger planCount);

NS_ASSUME_NONNULL_END
