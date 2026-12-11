//
//  ContentView.swift
//  IPSweep · IPSweep
//
//  Main window: device table or tiles, toolbar, status footer and detail inspector.
//

import IPSweepCore
import SwiftUI

/// The main window's root view.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.showHiddenDevices) private var showHidden = false
    @AppStorage(Preferences.deviceViewMode) private var viewMode = DeviceViewMode.list
    @AppStorage(Preferences.liveRefreshSeconds) private var refreshSeconds = 5
    @State private var sortOrder = [KeyPathComparator(\Device.ip)]
    @State private var showInspector = true
    @State private var showNetworkInfo = false
    @State private var portScanTarget: Device?
    @State private var pingTarget: Device?
    @State private var showAddDevice = false
    @Environment(\.openWindow) private var openWindow

    private var rows: [Device] {
        model.visibleDevices(showHidden: showHidden).sorted(using: sortOrder)
    }

    var body: some View {
        @Bindable var model = model
        // A real container (not Group) so the live loop's task survives switching layouts.
        VStack(spacing: 0) {
            switch viewMode {
            case .list:
                DeviceTable(rows: rows, sortOrder: $sortOrder, portScanTarget: $portScanTarget, pingTarget: $pingTarget)
            case .tiles:
                DeviceTileGrid(rows: rows, portScanTarget: $portScanTarget, pingTarget: $pingTarget)
            }
        }
            .safeAreaInset(edge: .top, spacing: 0) {
                LiveStatusBar(rows: rows, interval: TimeInterval(refreshSeconds))
            }
            // Live pings drive the animations in both layouts while the window is open.
            .task(id: LiveLoopKey(seconds: refreshSeconds, isPaused: model.live.isPaused)) {
                guard !model.live.isPaused else { return }
                // Re-read each round so filter, search and new devices take effect at once.
                await model.live.run(every: TimeInterval(max(1, refreshSeconds))) {
                    model.isScanning ? nil : model.visibleDevices(showHidden: showHidden)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { StatusFooter() }
            .inspector(isPresented: $showInspector) {
                Group {
                    if model.selection.count == 1, let id = model.selection.first, let device = model.records[id] {
                        DeviceDetailView(device: device, portScanTarget: $portScanTarget, pingTarget: $pingTarget)
                    } else {
                        ContentUnavailableView(model.selection.isEmpty ? "No Selection" : "\(model.selection.count) Devices",
                                               systemImage: "network",
                                               description: Text("Select a device to see its details."))
                    }
                }
                .inspectorColumnWidth(min: 280, ideal: 320, max: 460)
            }
            .searchable(text: $model.searchText, placement: .toolbar, prompt: "Name, IP, MAC, vendor")
            .navigationTitle("IPSweep")
            .navigationSubtitle(subtitle)
            .toolbar { toolbar }
            .sheet(item: $portScanTarget) { device in
                PortScanView(device: device)
            }
            .sheet(item: $pingTarget) { device in
                PingView(device: device)
            }
            .sheet(isPresented: $showAddDevice) { AddDeviceView() }
            .sheet(isPresented: Binding(get: { model.editingDeviceID != nil },
                                        set: { if !$0 { model.editingDeviceID = nil } })) {
                if let id = model.editingDeviceID, let device = model.records[id] {
                    DeviceEditSheet(device: device)
                } else {
                    // The record was removed or re-keyed by a scan; close rather than strand an empty sheet.
                    Color.clear.frame(width: 1, height: 1).onAppear { model.editingDeviceID = nil }
                }
            }
            .alert("IPSweep", isPresented: Binding(get: { model.alertMessage != nil },
                                                   set: { if !$0 { model.alertMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.alertMessage ?? "")
            }
    }

    private struct LiveLoopKey: Equatable {
        let seconds: Int
        let isPaused: Bool
    }

    private var subtitle: String {
        guard let interface = model.selectedInterface else { return "Not connected" }
        return "\(interface.displayName) · \(model.scopeDescription)"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        @Bindable var model = model
        ToolbarItemGroup(placement: .navigation) {
            Button {
                model.isScanning ? model.stop() : model.scan()
            } label: {
                Label(model.isScanning ? "Stop" : "Scan",
                      systemImage: model.isScanning ? "stop.fill" : "arrow.clockwise")
            }
            .help(model.isScanning ? "Stop the current scan (⌘R)" : "Scan the network now (⌘R)")
        }
        ToolbarItemGroup {
            Picker("View", selection: $viewMode) {
                ForEach(DeviceViewMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.symbolName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .help("Show devices as a list or as live tiles (⌘1, ⌘2)")

            Picker("Interface", selection: Binding(get: { model.selectedInterface?.id },
                                                   set: { model.selectedInterfaceID = $0 })) {
                ForEach(model.interfaces) { interface in
                    Text("\(interface.displayName) (\(interface.name))").tag(Optional(interface.id))
                }
            }
            .frame(minWidth: 160)
            .help("Network interface to scan")
            .disabled(model.isScanning)

            Picker("Filter", selection: $model.filter) {
                ForEach(DeviceFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Show all, online, offline, unknown, known or watched devices")

            Button {
                showAddDevice = true
            } label: {
                Label("Add Device", systemImage: "plus")
            }
            .help("Add a device by IP address")

            Button {
                openWindow(id: "history")
            } label: {
                Label("History", systemImage: "clock.arrow.circlepath")
            }
            .help("Arrivals and departures over time")

            Button {
                showNetworkInfo.toggle()
            } label: {
                Label("Network Info", systemImage: "info.circle")
            }
            .popover(isPresented: $showNetworkInfo, arrowEdge: .bottom) { NetworkInfoView() }
            .help("Details about this network")

            Button {
                showInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help("Show or hide device details")
        }
    }
}

/// The sortable device table with its context menu. Columns can be shown, hidden and
/// reordered from the header's context menu; the layout is remembered.
struct DeviceTable: View {
    @Environment(AppModel.self) private var model
    let rows: [Device]
    @Binding var sortOrder: [KeyPathComparator<Device>]
    @Binding var portScanTarget: Device?
    @Binding var pingTarget: Device?
    @State private var columns = DeviceTable.loadColumns()

    var body: some View {
        @Bindable var model = model
        let duplicates = model.duplicateMACs
        let live = model.live
        // Row positions stagger each round's ripples into a wave down the list.
        let order = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
        Table(rows, selection: $model.selection, sortOrder: $sortOrder, columnCustomization: $columns) {
            TableColumn("") { device in
                LiveStatusDot(device: device, stats: live.stats[device.id],
                              waveDelay: min(Double(order[device.id] ?? 0) * 0.03, 1.5))
            }
            .width(16)
            .customizationID("status")
            .disabledCustomizationBehavior(.visibility)

            TableColumn("Name", value: \.displayName) { device in
                HStack(spacing: 8) {
                    Image(systemName: device.kind.symbolName)
                        .foregroundStyle(device.isOnline ? .primary : .secondary)
                        .frame(width: 20)
                    Text(device.displayName)
                        .foregroundStyle(device.isOnline ? .primary : .secondary)
                    if device.isGateway { Badge(text: "Gateway") }
                    if device.isThisMac { Badge(text: "This Mac") }
                    if model.isNew(device) { Badge(text: "New", tint: .orange) }
                    if device.isWatched { Image(systemName: "eye").foregroundStyle(.secondary).help("Watched") }
                }
            }
            .width(min: 180, ideal: 260)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)

            TableColumn("IP Address", value: \.ip) { device in
                Text(device.ip.description).monospacedDigit()
            }
            .width(min: 100, ideal: 120)
            .customizationID("ip")

            TableColumn("MAC Address", value: \.macLabel) { device in
                HStack(spacing: 4) {
                    Text(device.macLabel).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                    if let mac = device.mac, duplicates.contains(mac) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .help("Another online device reports the same MAC address")
                    }
                }
            }
            .width(min: 120, ideal: 150)
            .customizationID("mac")

            TableColumn("Manufacturer", value: \.vendorLabel)
                .width(min: 100, ideal: 150)
                .customizationID("vendor")

            TableColumn("Type", value: \.kind.label)
                .width(min: 80, ideal: 110)
                .customizationID("type")

            TableColumn("Hostname", value: \.hostnameLabel)
                .width(min: 100, ideal: 160)
                .customizationID("hostname")
                .defaultVisibility(.hidden)

            TableColumn("IPv6", value: \.ipv6Label) { device in
                Text(device.ipv6Label).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                    .help(device.ipv6.joined(separator: "\n"))
            }
            .width(min: 120, ideal: 220)
            .customizationID("ipv6")
            .defaultVisibility(.hidden)

            TableColumn("Latency", value: \.latencySortKey) { device in
                LiveLatencyCell(device: device, stats: live.stats[device.id])
            }
            .width(min: 110, ideal: 120)
            .customizationID("latency")

            TableColumn("Last Seen", value: \.lastSeen) { device in
                Text(device.isOnline ? "Now" : device.lastSeen.formatted(.relative(presentation: .named)))
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 110)
            .customizationID("lastSeen")
        }
        .animation(.snappy, value: rows.map(\.id))
        .onChange(of: columns) { DeviceTable.saveColumns(columns) }
        .contextMenu(forSelectionType: Device.ID.self) { ids in
            DeviceContextMenu(ids: ids, portScanTarget: $portScanTarget, pingTarget: $pingTarget)
        } primaryAction: { ids in
            // Double-click edits the device; Open in Browser is in the context menu.
            if ids.count == 1, let id = ids.first { model.editingDeviceID = id }
        }
        .overlay { EmptyDevicesView(isEmpty: rows.isEmpty) }
    }

    private static func loadColumns() -> TableColumnCustomization<Device> {
        UserDefaults.standard.data(forKey: Preferences.columnCustomization)
            .flatMap { try? JSONDecoder().decode(TableColumnCustomization<Device>.self, from: $0) } ?? .init()
    }

    private static func saveColumns(_ columns: TableColumnCustomization<Device>) {
        UserDefaults.standard.set(try? JSONEncoder().encode(columns), forKey: Preferences.columnCustomization)
    }
}

/// Right-click actions for one or more selected devices.
struct DeviceContextMenu: View {
    @Environment(AppModel.self) private var model
    let ids: Set<Device.ID>
    @Binding var portScanTarget: Device?
    @Binding var pingTarget: Device?

    var body: some View {
        let devices = ids.compactMap { model.records[$0] }
        if devices.count == 1, let device = devices.first {
            Button("Rename / Edit Details…") { model.editingDeviceID = device.id }
            Divider()
            Button("Open in Browser") { model.open(device, scheme: "http") }
            Button("Ping…") { pingTarget = device }
            Button("Scan Ports…") { portScanTarget = device }
            if device.mac != nil { Button("Wake on LAN") { model.wake(device) } }
            Divider()
            Button("Copy IP Address") { copy(device.ip.description) }
            if let mac = device.mac { Button("Copy MAC Address") { copy(mac.description) } }
            if let hostname = device.hostname { Button("Copy Hostname") { copy(hostname) } }
            if let ipv6 = device.ipv6.first { Button("Copy IPv6 Address") { copy(ipv6) } }
            Divider()
        }
        let allTrusted = devices.allSatisfy(\.isTrusted)
        Button(allTrusted ? "Mark as Unknown" : "Mark as Known") {
            ids.forEach { id in model.update(id) { $0.isTrusted = !allTrusted } }
        }
        let allWatched = devices.allSatisfy(\.isWatched)
        Button(allWatched ? "Stop Watching" : "Watch Arrivals and Departures") {
            ids.forEach { id in model.update(id) { $0.isWatched = !allWatched } }
        }
        let allHidden = devices.allSatisfy(\.isHidden)
        Button(allHidden ? "Unhide" : "Hide") {
            ids.forEach { id in model.update(id) { $0.isHidden = !allHidden } }
        }
        Button("Copy Details") {
            copy(ScanExporter.tsv(devices.sorted { $0.ip < $1.ip }))
        }
        Menu("Export Selection") {
            ForEach(ExportFormat.allCases) { format in
                Button(format.label) { model.export(devices.sorted { $0.ip < $1.ip }, as: format) }
            }
        }
        Divider()
        Button("Remove from History", role: .destructive) { model.remove(ids) }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Scan progress and device counts along the bottom edge.
struct StatusFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            if model.isScanning {
                ProgressView(value: model.progress)
                    .progressViewStyle(.linear)
                    .frame(width: 120)
                Text(model.phase?.rawValue ?? "Scanning")
            } else if let date = model.lastScanDate {
                let duration = model.lastScanDuration.map { String(format: " in %.1fs", $0) } ?? ""
                Text("Last scan \(date.formatted(date: .omitted, time: .shortened))\(duration)")
            } else {
                Text("Not scanned yet")
            }
            Spacer()
            Text("\(model.onlineCount) online · \(model.records.count) known")
            Text(model.vendorStatus).foregroundStyle(.tertiary)
            Text(AppVersion.label)
                .foregroundStyle(.tertiary)
                .help(["IPSweep \(AppVersion.label)", AppVersion.buildDetails].compactMap { $0 }.joined(separator: "\n"))
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

/// The colour a live latency or loss figure is drawn in.
extension LatencyGrade {
    var color: Color {
        switch self {
        case .good: .green
        case .fair: .orange
        case .poor: .red
        }
    }
}

/// A small capsule label such as "Gateway" or "New".
struct Badge: View {
    let text: String
    var tint: Color = .accentColor

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(tint.opacity(0.18), in: Capsule())
            .foregroundStyle(tint)
    }
}

extension Device {
    var macLabel: String { mac?.description ?? "—" }
    var vendorLabel: String { vendor ?? "" }
    var hostnameLabel: String { hostname ?? "" }
    var ipv6Label: String { ipv6.first ?? "" }
    /// Sorts unreachable or unmeasured devices last. Uses the last scan's latency, not the live
    /// value the cell shows, so a sorted list doesn't reshuffle every ping round.
    var latencySortKey: Double { reachability == .ping ? latency ?? .infinity : .infinity }

    /// A single reply's colour: green, orange or red by the thresholds on ``PingHistory``.
    static func latencyColor(_ latency: TimeInterval) -> Color { LatencyGrade(latency).color }

    var statusColor: Color {
        switch reachability {
        case .ping: .green
        case .tcp, .arp: .yellow
        case .offline: .secondary.opacity(0.4)
        }
    }

    var statusHelp: String {
        switch reachability {
        case .ping: latency.map { String(format: "Online · %.0f ms", $0 * 1000) } ?? "Online"
        case .tcp: "Online · ignores ping, answered TCP"
        case .arp: "Online · only answered ARP"
        case .offline: "Offline"
        }
    }
}
