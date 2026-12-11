//
//  DeviceTileView.swift
//  IPSweep · IPSweep
//
//  Tile layout for the main window: one animated card per device, kept fresh by live pings.
//  Shared live pieces (status bar, ripple, sparkline) are in LiveViews.swift.
//

import IPSweepCore
import SwiftUI

/// A grid of device tiles; each tile ripples as its live ping reply comes back.
struct DeviceTileGrid: View {
    @Environment(AppModel.self) private var model
    let rows: [Device]
    @Binding var portScanTarget: Device?
    @Binding var pingTarget: Device?

    private let columns = [GridItem(.adaptive(minimum: 190, maximum: 240), spacing: 10)]

    var body: some View {
        let live = model.live
        ScrollView {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, device in
                    DeviceTile(device: device,
                               stats: live.stats[device.id],
                               isSelected: model.selection.contains(device.id),
                               isNew: model.isNew(device),
                               waveDelay: min(Double(index) * 0.03, 1.5))
                        .onTapGesture { select(device) }
                        // Double-click edits the device; Open in Browser is in the context menu.
                        .simultaneousGesture(TapGesture(count: 2).onEnded { model.editingDeviceID = device.id })
                        .contextMenu {
                            DeviceContextMenu(ids: model.selection.contains(device.id) ? model.selection : [device.id],
                                              portScanTarget: $portScanTarget, pingTarget: $pingTarget)
                        }
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .padding(12)
            .animation(.spring(duration: 0.4), value: rows.map(\.id))
        }
        .background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { model.selection = [] }
        }
        .overlay { EmptyDevicesView(isEmpty: rows.isEmpty) }
    }

    /// Click selects one tile; ⌘-click adds or removes it from the selection.
    private func select(_ device: Device) {
        if NSEvent.modifierFlags.contains(.command) {
            if model.selection.remove(device.id) == nil { model.selection.insert(device.id) }
        } else {
            model.selection = [device.id]
        }
    }
}

/// One device's card: icon with a ping ripple, latest latency, identity and a reply sparkline.
private struct DeviceTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let device: Device
    let stats: LiveMonitor.Stats?
    let isSelected: Bool
    let isNew: Bool
    /// Delay before this tile ripples, so each round sweeps across the grid as a wave.
    let waveDelay: Double
    @State private var ripple = 0
    /// Bumped after ``waveDelay`` so the icon bounces as the ripple wave reaches this tile.
    @State private var bounce = 0
    @State private var isHovering = false

    var body: some View {
        let state = LiveState(device: device, stats: stats)
        let tint = state.color(for: device)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                icon(state: state, tint: tint)
                if device.isWatched {
                    Image(systemName: "eye").font(.caption).foregroundStyle(.secondary).help("Watched")
                }
                Spacer(minLength: 4)
                latencyText(state)
                    .fixedSize()
            }
            // The name and addresses get the card's full width; long names wrap to a second
            // line and then shrink slightly rather than truncate.
            VStack(alignment: .leading, spacing: 2) {
                Text(device.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .fixedSize(horizontal: false, vertical: true)
                Text(device.ip.description)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Text(hostnameLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detailLine)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            // Pushes badges and sparkline to the bottom so every card in the grid matches.
            Spacer(minLength: 0)
            HStack(spacing: 3) {
                if device.isGateway { Badge(text: "Gateway") }
                if device.isThisMac { Badge(text: "This Mac") }
                if isNew { Badge(text: "New", tint: .orange) }
                if let (loss, grade) = visibleLoss(state) {
                    Badge(text: "\(Int((loss * 100).rounded()))% loss", tint: grade.color)
                }
            }
            .frame(height: 15, alignment: .leading)
            Sparkline(samples: stats?.samples ?? [], timeoutsAreExpected: state == .silent)
                .frame(height: 16)
        }
        .frame(minHeight: 150, alignment: .top)
        .padding(10)
        .background { card(tint: tint, state: state) }
        .opacity(state == .offline ? 0.55 : 1)
        .saturation(state == .offline ? 0 : 1)
        .scaleEffect(isHovering && !reduceMotion ? 1.03 : 1)
        .shadow(color: .black.opacity(isHovering ? 0.18 : 0.05), radius: isHovering ? 8 : 2, y: isHovering ? 3 : 1)
        .animation(.spring(duration: 0.25), value: isHovering)
        .animation(.easeInOut(duration: 0.4), value: state)
        .onHover { isHovering = $0 }
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        // onChange rather than task(id:) so tiles don't all ripple as they appear or scroll in.
        .onChange(of: stats?.pulses) {
            if stats?.lastReplied == true, !reduceMotion { ripple += 1 }
        }
        .task(id: ripple) {
            guard ripple > 0 else { return }
            try? await Task.sleep(for: .seconds(waveDelay))
            if !Task.isCancelled { bounce += 1 }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(helpText)
    }

    /// The DNS name when it adds something beyond the display name; a space keeps the line's height.
    private var hostnameLine: String {
        guard let hostname = device.hostname, hostname != device.displayName else { return " " }
        return hostname
    }

    /// Manufacturer and model or type, e.g. "Apple · Mac mini".
    private var detailLine: String {
        [device.vendor, device.model ?? device.kind.label].compactMap { $0 }.joined(separator: " · ")
    }

    private var helpText: String {
        [LiveState(device: device, stats: stats).help(for: device), device.hostname, device.mac.map { "MAC \($0)" }].compactMap { $0 }.joined(separator: "\n")
    }

    /// Loss is only news for a device that answers ping; one that ignores it always "loses".
    private func visibleLoss(_ state: LiveState) -> (Double, LatencyGrade)? {
        guard state != .offline, state != .silent, let stats, let grade = stats.lossGrade else { return nil }
        return (stats.loss, grade)
    }

    private func icon(state: LiveState, tint: Color) -> some View {
        ZStack {
            if !reduceMotion, state != .offline {
                RippleRing(trigger: ripple, color: tint, delay: waveDelay)
                RippleRing(trigger: ripple, color: tint, delay: waveDelay + 0.18)
            }
            Circle()
                .fill(tint.opacity(state.isAlive ? 0.18 : 0.08))
            Circle()
                .strokeBorder(tint.opacity(state.isAlive ? 0.5 : 0.2), lineWidth: 1)
            Image(systemName: device.kind.symbolName)
                .font(.callout)
                .foregroundStyle(state.isAlive ? tint : .secondary)
                .symbolEffect(.bounce, value: bounce)
        }
        .frame(width: 30, height: 30)
    }

    @ViewBuilder
    private func latencyText(_ state: LiveState) -> some View {
        switch state {
        case .reply(let rtt, let grade):
            Text("\(rtt * 1000, format: .number.precision(.fractionLength(rtt < 0.01 ? 1 : 0))) ms")
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(grade.color)
                .contentTransition(.numericText(value: rtt))
                .animation(.snappy, value: rtt)
        case .missed:
            Text("Missed")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
        case .lost:
            Label("No reply", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.red)
                .symbolEffect(.pulse, isActive: !reduceMotion)
        default:
            Text(state.label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    private func card(tint: Color, state: LiveState) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return shape
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay {
                shape.fill(LinearGradient(colors: [tint.opacity(state.isAlive ? 0.14 : 0.04), .clear],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                shape.strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.08),
                                   lineWidth: isSelected ? 2 : 1)
            }
    }
}

/// Shown over the list or tiles when nothing matches.
struct EmptyDevicesView: View {
    @Environment(AppModel.self) private var model
    let isEmpty: Bool

    var body: some View {
        if isEmpty {
            if model.isScanning {
                ProgressView("Scanning…")
            } else if !model.searchText.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            } else {
                ContentUnavailableView("No Devices", systemImage: "network",
                                       description: Text("Click Scan to look for devices on your network."))
            }
        }
    }
}
