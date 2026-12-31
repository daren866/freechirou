// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import Foundation

/// Seconds on a monotonic clock, for the intervals an application measures
/// itself (Caps Lock, the plug timers, a start's elapsed time). It is not
/// `ProcessInfo.systemUptime`: that reads the system boot time, a
/// required-reason API that the application's privacy manifest would have to
/// declare, and nothing here compares a reading with another clock's
/// timestamp. A reading counts from the first one the process takes.
///
/// `CLOCK_MONOTONIC` and `CLOCK_UPTIME_RAW` are available from iOS 10, so the
/// clock works on iOS 15 without `UmlClock` or `UmlSuspendingClock`.
public nonisolated enum MonotonicClock {
    private static let continuousOrigin = continuousRawSeconds()
    private static let suspendingOrigin = suspendingRawSeconds()

    /// Seconds on `CLOCK_MONOTONIC`, which keeps running while the device
    /// sleeps.
    public static func continuousRawSeconds() -> Double {
        rawSeconds(CLOCK_MONOTONIC)
    }

    /// Seconds on `CLOCK_UPTIME_RAW`, which stands still while the device
    /// sleeps, as `systemUptime` did: a start's time on the boot screen does
    /// not grow across a sleep.
    public static func suspendingRawSeconds() -> Double {
        rawSeconds(CLOCK_UPTIME_RAW)
    }

    /// Runs while the device sleeps.
    public static func continuousSeconds() -> Double {
        continuousRawSeconds() - continuousOrigin
    }

    /// Stands still while the device sleeps.
    public static func suspendingSeconds() -> Double {
        suspendingRawSeconds() - suspendingOrigin
    }

    private static func rawSeconds(_ clock: clockid_t) -> Double {
        var time = timespec()
        guard clock_gettime(clock, &time) == 0 else { return 0 }
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }
}
