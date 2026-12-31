// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// A monotonic instant that only uses APIs available from iOS 15.0. `Duration`
/// is part of the Swift standard library; `UmlClock`, `UmlSuspendingClock`
/// and `Task.sleep(for:)` are not on iOS 15.
public struct UmlClockInstant: Comparable, Sendable {
    public let seconds: Double

    public init(_ seconds: Double) {
        self.seconds = seconds
    }

    public static var now: UmlClockInstant { UmlClock.now }

    public static func < (lhs: UmlClockInstant, rhs: UmlClockInstant) -> Bool {
        lhs.seconds < rhs.seconds
    }

    public static func + (lhs: UmlClockInstant, rhs: Duration) -> UmlClockInstant {
        UmlClockInstant(lhs.seconds + rhs.secondsValue)
    }

    public static func - (lhs: UmlClockInstant, rhs: UmlClockInstant) -> Duration {
        .seconds(lhs.seconds - rhs.seconds)
    }

    public static func - (lhs: UmlClockInstant, rhs: Duration) -> UmlClockInstant {
        UmlClockInstant(lhs.seconds - rhs.secondsValue)
    }

    public func advanced(by duration: Duration) -> UmlClockInstant {
        self + duration
    }

    public func duration(to other: UmlClockInstant) -> Duration {
        .seconds(other.seconds - seconds)
    }
}

extension Duration {
    /// The duration in seconds, as a floating-point value.
    public var secondsValue: Double {
        let components = self.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    var sleepNanoseconds: UInt64? {
        let value = secondsValue
        guard value.isFinite, value > 0 else { return nil }
        return UInt64(min(value, Double(UInt64.max) / 1e9) * 1e9)
    }
}

/// The continuous monotonic clock (keeps running while the device sleeps).
public struct UmlClock: Sendable {
    public typealias Instant = UmlClockInstant

    public static var now: Instant { Instant(MonotonicClock.continuousRawSeconds()) }
    public var now: Instant { Self.now }

    public init() {}

    public static func sleep(for duration: Duration) async throws {
        guard let nanoseconds = duration.sleepNanoseconds else { return }
        try await Task.sleep(nanoseconds: nanoseconds)
    }

    public func sleep(for duration: Duration) async throws {
        try Self.sleep(for: duration)
    }

    public static func sleep(until deadline: Instant) async throws {
        try await sleep(for: deadline.duration(to: .now))
    }

    public func sleep(until deadline: Instant) async throws {
        try Self.sleep(until: deadline)
    }
}

/// The suspending monotonic clock (stops while the device sleeps).
public struct UmlSuspendingClock: Sendable {
    public typealias Instant = UmlClockInstant

    public static var now: Instant { Instant(MonotonicClock.suspendingRawSeconds()) }
    public var now: Instant { Self.now }

    public init() {}

    public static func sleep(for duration: Duration) async throws {
        try await UmlClock.sleep(for: duration)
    }

    public func sleep(for duration: Duration) async throws {
        try Self.sleep(for: duration)
    }

    public static func sleep(until deadline: Instant) async throws {
        try await UmlClock.sleep(until: deadline)
    }

    public func sleep(until deadline: Instant) async throws {
        try Self.sleep(until: deadline)
    }
}
