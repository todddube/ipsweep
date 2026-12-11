//
//  LiveViews.swift
//  IPSweep · IPSweep
//
//  Live-ping pieces shared by the list and tile layouts: status bar, ripple, sparkline and cells.
//

import IPSweepCore
import SwiftUI

/// The strip above the list or tiles: what is replying, average latency and a countdown to the next round.
struct LiveStatusBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let rows: [Device]
    let interval: TimeInterval

    var body: some View {
        let live = model.live
        let isPaused = live.isPaused
        // Replying devices, and each one's smoothed latency so a momentary Wi-Fi stall that
        // slows every reply at once doesn't turn the average red.
        let rtts = rows.compactMap { row in live.stats[row.id].flatMap { $0.lastReplied ? $0.smoothedRTT : nil } }
        HStack(spacing: 10) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .foregroundStyle(isPaused ? Color.secondary : Color.green)
                .symbolEffect(.variableColor.iterative.reversing, isActive: live.isPinging && !reduceMotion)
                .frame(width: 20)
            if isPaused {
                Text("Live pings paused")
            } else if model.isScanning {
                Text("Paused while scanning")
            } else if let failure = live.failure {
                Text(failure).foregroundStyle(.red)
            } else if live.lastRound == nil {
                Text("Pinging \(rows.count) device\(rows.count == 1 ? "" : "s")…")
            } else {
                Text("\(rtts.count) of \(rows.count) replying")
                    .contentTransition(.numericText(value: Double(rtts.count)))
                if !rtts.isEmpty {
                    Text("·").foregroundStyle(.tertiary)
                    let average = rtts.reduce(0, +) / Double(rtts.count)
                    Text("avg \(average * 1000, format: .number.precision(.fractionLength(1))) ms")
                        .foregroundStyle(Device.latencyColor(average))
                        .contentTransition(.numericText(value: average))
                }
            }
            Spacer()
            if !isPaused, !model.isScanning, let next = live.nextRound {
                CountdownRing(due: next, interval: interval)
                    .help("Next ping round")
            }
            Button {
                live.isPaused.toggle()
            } label: {
                Image(systemName: isPaused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(.borderless)
            .help(isPaused ? "Resume live pings" : "Pause live pings")
        }
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .animation(.snappy, value: live.lastRound)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(.bar)
    }
}

/// A small ring that drains as the next live round approaches.
private struct CountdownRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let due: Date
    let interval: TimeInterval

    var body: some View {
        TimelineView(.periodic(from: .now, by: reduceMotion ? 1 : 1.0 / 20)) { context in
            let remaining = max(0, due.timeIntervalSince(context.date))
            let fraction = interval > 0 ? remaining / interval : 0
            HStack(spacing: 6) {
                Text("\(Int(remaining.rounded(.up)))s")
                ZStack {
                    Circle().stroke(.quaternary, lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 14, height: 14)
            }
        }
    }
}

/// What the list's status dot and the tiles show about a device's latest live round.
///
/// Thresholds are in ``PingHistory``: latency is graded on the median of recent replies, and a
/// device that answers ping turns red only after ``PingHistory/lostAfterMisses`` misses in a row.
enum LiveState: Equatable {
    /// Replied to the latest ping; `grade` comes from the recent median, not this one reply.
    case reply(TimeInterval, grade: LatencyGrade)
    /// Online by TCP or ARP, but ignores ping.
    case silent
    /// Answers ping, but missed the latest round or two: usually a Wi-Fi hiccup, not an outage.
    case missed
    /// Answers ping, but missed several rounds in a row.
    case lost
    /// Offline per the last scan, and never answered a live ping.
    case offline
    /// Online per the last scan; no live round has reached it yet.
    case waiting

    init(device: Device, stats: LiveMonitor.Stats?) {
        guard let stats, !stats.samples.isEmpty else {
            self = device.isOnline ? .waiting : .offline
            return
        }
        if let rtt = stats.lastRTT {
            self = .reply(rtt, grade: LatencyGrade(stats.smoothedRTT ?? rtt))
        } else if device.reachability == .tcp || device.reachability == .arp {
            self = .silent
        } else if device.reachability == .ping || stats.hasEverReplied {
            self = stats.consecutiveMisses >= PingHistory.lostAfterMisses ? .lost : .missed
        } else {
            self = .offline
        }
    }

    func color(for device: Device) -> Color {
        switch self {
        case .reply(_, let grade): grade.color
        case .silent: .yellow
        case .missed: .orange
        case .lost: .red
        case .offline: .secondary
        case .waiting: device.statusColor
        }
    }

    var isAlive: Bool { self != .offline && self != .lost }

    var label: String {
        switch self {
        case .reply: "Replying"
        case .silent: "Ignores ping"
        case .missed: "Missed"
        case .lost: "No reply"
        case .offline: "Offline"
        case .waiting: "Waiting"
        }
    }
}

/// An expanding, fading ring played once per trigger change.
struct RippleRing: View {
    let trigger: Int
    let color: Color
    let delay: Double
    var lineWidth: CGFloat = 2
    var maxScale: Double = 1.9

    private struct Values {
        var scale = 1.0
        var opacity = 0.0
    }

    var body: some View {
        Circle()
            .stroke(color, lineWidth: lineWidth)
            .keyframeAnimator(initialValue: Values(), trigger: trigger) { content, value in
                content
                    .scaleEffect(value.scale)
                    .opacity(value.opacity)
            } keyframes: { _ in
                // A zero-length keyframe interpolates 0/0 into a NaN transform, which AppKit
                // traps on, so the hold always lasts a moment.
                let hold = max(delay, 0.01)
                KeyframeTrack(\.scale) {
                    LinearKeyframe(1.0, duration: hold)
                    CubicKeyframe(maxScale, duration: 1.0)
                }
                KeyframeTrack(\.opacity) {
                    LinearKeyframe(0, duration: hold)
                    LinearKeyframe(0.75, duration: 0.05)
                    CubicKeyframe(0, duration: 0.95)
                }
            }
            .allowsHitTesting(false)
    }
}

/// Recent ping replies as bars, newest on the right; a short tick marks a timeout: orange for a
/// lone miss, red within a run long enough to count as lost, grey for a device that ignores ping.
struct Sparkline: View {
    let samples: [TimeInterval?]
    /// Bar positions across the width; fewer makes wider bars.
    var slots = LiveMonitor.Stats.capacity
    /// Draws timeouts in grey rather than red, for devices known to ignore ping.
    var timeoutsAreExpected = false

    var body: some View {
        Canvas { context, size in
            let samples = samples.suffix(slots)
            let slot = size.width / CGFloat(slots)
            var baseline = Path()
            baseline.move(to: CGPoint(x: 0, y: size.height - 0.5))
            baseline.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
            context.stroke(baseline, with: .color(.secondary.opacity(0.25)), lineWidth: 1)

            // Square-root scale keeps a single slow reply from flattening the rest.
            let peak = max(samples.compactMap { $0 }.max() ?? 0, 0.005)
            let lostRuns = Self.lostRunIndices(Array(samples))
            for (offset, (index, sample)) in zip(samples.indices, samples).enumerated() {
                let x = size.width - CGFloat(samples.count - (index - samples.startIndex)) * slot
                let isNewest = index == samples.endIndex - 1
                if let sample {
                    let height = max(2, size.height * sqrt(sample / peak))
                    let rect = CGRect(x: x + 1, y: size.height - height, width: max(1, slot - 2), height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                                 with: .color(Device.latencyColor(sample).opacity(isNewest ? 1 : 0.55)))
                } else {
                    let rect = CGRect(x: x + 1, y: size.height - 4, width: max(1, slot - 2), height: 4)
                    let tint: Color = timeoutsAreExpected ? .secondary.opacity(0.35)
                        : (lostRuns.contains(offset) ? Color.red : Color.orange).opacity(isNewest ? 1 : 0.6)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(tint))
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// Positions of timeouts that sit in a run of at least ``PingHistory/lostAfterMisses``.
    private static func lostRunIndices(_ samples: [TimeInterval?]) -> Set<Int> {
        var result = Set<Int>()
        var runStart: Int?
        for index in 0...samples.count {
            if index < samples.count, samples[index] == nil {
                runStart = runStart ?? index
            } else if let start = runStart {
                if index - start >= PingHistory.lostAfterMisses { result.formUnion(start..<index) }
                runStart = nil
            }
        }
        return result
    }
}

/// The list's status dot: coloured by the latest live round, with a soft ripple on each reply
/// that travels down the list as a wave.
struct LiveStatusDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let device: Device
    let stats: LiveMonitor.Stats?
    let waveDelay: Double
    @State private var ripple = 0

    var body: some View {
        let state = LiveState(device: device, stats: stats)
        // Offline keeps the list's original faint grey rather than the tiles' stronger one.
        let tint = state == .offline ? device.statusColor : state.color(for: device)
        ZStack {
            if !reduceMotion, state.isAlive {
                RippleRing(trigger: ripple, color: tint, delay: waveDelay, lineWidth: 1.5, maxScale: 2.4)
            }
            Circle()
                .fill(tint)
                .frame(width: 8, height: 8)
                .shadow(color: state.isAlive ? tint.opacity(0.6) : .clear, radius: 2.5)
        }
        .frame(width: 10, height: 10)
        .animation(.easeInOut(duration: 0.4), value: state)
        .onChange(of: stats?.pulses) {
            if stats?.lastReplied == true, !reduceMotion { ripple += 1 }
        }
        .help(state.help(for: device))
    }
}

/// The list's latency cell: a mini sparkline of recent replies and the latest round-trip time,
/// which rolls to its new value each round. Falls back to the last scan's measurement.
struct LiveLatencyCell: View {
    let device: Device
    let stats: LiveMonitor.Stats?

    var body: some View {
        let state = LiveState(device: device, stats: stats)
        HStack(spacing: 8) {
            Sparkline(samples: stats?.samples ?? [], slots: 12, timeoutsAreExpected: state == .silent)
                .frame(width: 48, height: 12)
            Group {
                switch state {
                case .reply(let rtt, let grade):
                    text(rtt, grade: grade)
                case .missed:
                    Text("Missed").foregroundStyle(.orange)
                case .lost:
                    Text("No reply").foregroundStyle(.red)
                case .waiting where device.reachability == .ping && device.latency != nil:
                    text(device.latency ?? 0, grade: LatencyGrade(device.latency ?? 0))
                default:
                    Text("")
                }
            }
            .frame(minWidth: 52, alignment: .trailing)
        }
    }

    private func text(_ rtt: TimeInterval, grade: LatencyGrade) -> some View {
        Text("\(rtt * 1000, format: .number.precision(.fractionLength(rtt < 0.01 ? 1 : 0))) ms")
            .monospacedDigit()
            .foregroundStyle(grade.color)
            .contentTransition(.numericText(value: rtt))
            .animation(.snappy, value: rtt)
    }
}

extension LiveState {
    /// Tooltip text: the live result first, falling back to the last scan's description.
    func help(for device: Device) -> String {
        switch self {
        case .reply(let rtt, _): String(format: "Replying · %.1f ms", rtt * 1000)
        case .missed: "Missed the latest ping; replied before"
        case .lost: "No reply to the last \(PingHistory.lostAfterMisses) or more pings"
        case .offline: "Offline"
        case .silent, .waiting: device.statusHelp
        }
    }
}
