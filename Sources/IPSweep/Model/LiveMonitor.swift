//
//  LiveMonitor.swift
//  IPSweep · IPSweep
//
//  Repeated ICMP rounds over the visible devices, feeding the list and tile views' live stats.
//

import Foundation
import IPSweepCore
import Observation

/// How the main window lays out devices.
enum DeviceViewMode: String, CaseIterable, Identifiable {
    case list
    case tiles

    var id: String { rawValue }

    var label: String {
        switch self {
        case .list: "List"
        case .tiles: "Tiles"
        }
    }

    var symbolName: String {
        switch self {
        case .list: "list.bullet"
        case .tiles: "square.grid.2x2"
        }
    }
}

/// Pings a set of devices every few seconds and keeps a short reply history for each.
///
/// Results live here rather than in ``AppModel/records``: a live round is a lightweight
/// heartbeat, not a scan, so it neither marks devices offline nor writes history.
@MainActor
@Observable
final class LiveMonitor {
    /// One device's recent ping history.
    struct Stats: Equatable {
        /// Samples kept for the sparkline.
        static let capacity = 30

        /// Oldest first; nil marks a request that timed out.
        private(set) var samples: [TimeInterval?] = []
        /// Counts completed rounds, so views can animate each one.
        private(set) var pulses = 0

        /// The latest round's round-trip time, nil when it timed out or none has run.
        var lastRTT: TimeInterval? { samples.last ?? nil }
        var lastReplied: Bool { lastRTT != nil }

        /// Fraction of kept samples that timed out.
        var loss: Double {
            samples.isEmpty ? 0 : Double(samples.count { $0 == nil }) / Double(samples.count)
        }

        /// Appends one round's result, dropping the oldest beyond ``capacity``, and bumps ``pulses``.
        mutating func record(_ rtt: TimeInterval?) {
            samples.append(rtt)
            if samples.count > Self.capacity { samples.removeFirst(samples.count - Self.capacity) }
            pulses += 1
        }
    }

    /// Reply history per device; kept across pauses so the sparkline survives a toggle.
    private(set) var stats: [Device.ID: Stats] = [:]
    /// True while a round's requests are in flight.
    private(set) var isPinging = false
    /// When the latest round finished.
    private(set) var lastRound: Date?
    /// When the next round is due, while ``run(every:targets:)`` is active.
    /// The status bar's countdown ring reads it.
    private(set) var nextRound: Date?
    /// Set from the status bar's pause button; the window stops calling ``run(every:targets:)``.
    var isPaused = false
    /// Why the latest round couldn't be sent, if it failed.
    private(set) var failure: String?

    /// Runs rounds until the calling task is cancelled.
    ///
    /// - Parameters:
    ///   - interval: Time from the start of one round to the start of the next.
    ///   - targets: Devices to ping, read afresh each round; nil skips the round
    ///     (used while a full scan is already pinging the network).
    func run(every interval: TimeInterval, targets: () -> [Device]?) async {
        // A restarted loop (new interval, resume) begins before the cancelled one unwinds;
        // the generation stops the old loop from clearing the new one's state.
        generation += 1
        let current = generation
        while !Task.isCancelled {
            let due = Date().addingTimeInterval(interval)
            if let devices = targets(), !devices.isEmpty { await round(devices, generation: current) }
            guard generation == current else { return }
            nextRound = due
            do {
                try await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
            } catch {
                break
            }
        }
        guard generation == current else { return }
        nextRound = nil
        isPinging = false
    }

    private var generation = 0

    private func round(_ devices: [Device], generation current: Int) async {
        isPinging = true
        defer { if generation == current { isPinging = false } }
        do {
            let replies = try await NetworkScanner.ping(Array(Set(devices.map(\.ip))), timeout: 1.0)
            guard !Task.isCancelled else { return }
            // Several records can share an IP (a departed device whose address was reassigned);
            // a reply belongs only to the one most likely to hold it now.
            let owners = Dictionary(grouping: devices, by: \.ip).mapValues { group in
                group.max { ($0.isOnline ? 1 : 0, $0.lastSeen) < ($1.isOnline ? 1 : 0, $1.lastSeen) }!.id
            }
            // Other records at that IP drop their live history and fall back to what the scan
            // says, rather than logging timeouts or keeping a reply that was really the owner's.
            for device in devices {
                if owners[device.ip] == device.id {
                    stats[device.id, default: Stats()].record(replies[device.ip])
                } else {
                    stats[device.id] = nil
                }
            }
            lastRound = Date()
            failure = nil
        } catch {
            failure = "Couldn’t send pings: \(error)"
        }
    }
}
