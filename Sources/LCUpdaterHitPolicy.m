// LCAppUpdater — expanded hit-region policy. See the header.

#import "LCUpdaterHitPolicy.h"

const CGFloat LCUpdaterMinimumHitHeight = 44.0;
const CGFloat LCUpdaterSourcesErrorRetryHeight = 36.0;
const CGFloat LCUpdaterSourcesErrorTopPadding = 5.0;
const CGFloat LCUpdaterSourcesErrorBottomPadding = 4.0;

NSValue *LCUpdaterHitValueWithFrame(CGRect frame) {
    return [NSValue valueWithBytes:&frame objCType:@encode(CGRect)];
}

CGRect LCUpdaterHitFrameFromValue(NSValue *value) {
    CGRect frame = CGRectZero;
    [value getValue:&frame];
    return frame;
}

CGRect LCUpdaterExpandedHitFrame(CGRect frame) {
    CGFloat extraY = MAX(0.0, (LCUpdaterMinimumHitHeight - CGRectGetHeight(frame)) / 2.0);
    return CGRectInset(frame, 0, -extraY);
}

NSArray<NSNumber *> *LCUpdaterExpandedHitCandidateIndexes(
        NSArray<NSValue *> *frames, CGPoint point) {
    NSMutableArray<NSNumber *> *candidates = [NSMutableArray array];
    // Back-to-front collection order, so walk in reverse:
    // the topmost button is the first candidate.
    for (NSInteger i = (NSInteger)frames.count - 1; i >= 0; i--) {
        if (CGRectContainsPoint(
                LCUpdaterHitFrameFromValue(frames[(NSUInteger)i]),
                point)) {
            [candidates addObject:@(i)];
        }
    }
    return candidates;
}

BOOL LCUpdaterHitShouldReroute(LCUpdaterHitKind kind) {
    return kind == LCUpdaterHitKindPlainArea;
}
