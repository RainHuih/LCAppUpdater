#import "LCUpdaterDownloadSpeedPolicy.h"
#include <math.h>
double LCUpdaterSmoothedSpeed(double previous, double sample) {
    if (!isfinite(sample) || sample <= 0) return previous > 0 && isfinite(previous) ? previous : 0;
    if (!isfinite(previous) || previous <= 0) return sample;
    return previous * 0.7 + sample * 0.3;
}
double LCUpdaterDownloadETASeconds(int64_t received, int64_t expected, double speed) {
    if (expected <= 0 || !isfinite(speed) || speed <= 0) return -1;
    if (received >= expected) return 0;
    double eta = (double)(expected - MAX(received, 0)) / speed;
    // A denormal speed makes the quotient overflow to inf;
    // that is unknown, not a duration formatters can show.
    return isfinite(eta) ? eta : -1;
}
