//
//  PingHistory.swift
//  IPSweepCore · IPSweep
//
//  A device's recent live-ping results and the rules that grade them for display.
//

import Foundation

/// How good a round-trip time is for a LAN host.
public enum LatencyGrade: Sendable, Equatable {
    /// Under ``PingHistory/fairLatency``: normal for wired and Wi-Fi LAN hosts.
    case good
    /// Under ``PingHistory/poorLatency``: a busy mesh hop or a dozing Wi-Fi radio.
    case fair
    /// At or above ``PingHistory/poorLatency``.
    case poor

    /// Grades one round-trip time against the ``PingHistory`` thresholds.
    public init(_ rtt: TimeInterval) {
        switch rtt {
        case ..<PingHistory.fairLatency: self = .good
        case ..<PingHistory.poorLatency: self = .fair
        default: self = .poor
        }
    }
}

/// One device's recent ping replies, oldest first, with the thresholds that decide when the
/// app warns about it.
///
/// Wi-Fi links stall for a moment now and then (background channel scans, power save), and
/// every device pinged in that moment looks slow or silent at once. So a single slow reply or
/// a single timeout is not enough to flag a device: latency is graded on the median of recent
/// replies, and a device only counts as down after ``lostAfterMisses`` misses in a row.
public struct PingHistory: Sendable, Equatable {
    /// Samples kept for the sparkline and loss figure.
    public static let capacity = 30
    /// Replies at or above this are graded ``LatencyGrade/fair``.
    public static let fairLatency: TimeInterval = 0.050
    /// Replies at or above this are graded ``LatencyGrade/poor``.
    public static let poorLatency: TimeInterval = 0.250
    /// Recent replies whose median sets the device's latency grade.
    public static let smoothingWindow = 3
    /// Consecutive timeouts before a device that answers ping is reported as not replying.
    public static let lostAfterMisses = 2
    /// Samples needed before loss is graded ``LatencyGrade/poor``; fewer could be one bad moment.
    public static let minimumSamplesForLoss = 10
    /// Loss above this fraction is graded ``LatencyGrade/poor``; any loss at all is ``LatencyGrade/fair``.
    public static let poorLoss = 0.2

    /// Oldest first; nil marks a request that timed out.
    public private(set) var samples: [TimeInterval?] = []
    /// Counts recorded rounds, so views can animate each one.
    public private(set) var pulses = 0

    public init() {}

    /// The latest round's round-trip time, nil when it timed out or none has run.
    public var lastRTT: TimeInterval? { samples.last ?? nil }
    public var lastReplied: Bool { lastRTT != nil }
    public var hasEverReplied: Bool { samples.contains { $0 != nil } }

    /// Timeouts since the latest reply.
    public var consecutiveMisses: Int {
        samples.reversed().prefix { $0 == nil }.count
    }

    /// Median of the last ``smoothingWindow`` replies, so one spike doesn't recolour the device.
    public var smoothedRTT: TimeInterval? {
        let recent = samples.compactMap { $0 }.suffix(Self.smoothingWindow).sorted()
        guard !recent.isEmpty else { return nil }
        return recent[recent.count / 2]
    }

    /// Fraction of kept samples that timed out.
    public var loss: Double {
        samples.isEmpty ? 0 : Double(samples.count { $0 == nil }) / Double(samples.count)
    }

    /// How alarming ``loss`` is: nil without loss, and never ``LatencyGrade/poor`` on a short history.
    public var lossGrade: LatencyGrade? {
        guard loss > 0 else { return nil }
        return loss > Self.poorLoss && samples.count >= Self.minimumSamplesForLoss ? .poor : .fair
    }

    /// Appends one round's result, dropping the oldest beyond ``capacity``, and bumps ``pulses``.
    public mutating func record(_ rtt: TimeInterval?) {
        samples.append(rtt)
        if samples.count > Self.capacity { samples.removeFirst(samples.count - Self.capacity) }
        pulses += 1
    }
}
