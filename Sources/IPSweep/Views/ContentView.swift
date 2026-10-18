//
//  ContentView.swift
//  IPSweep · IPSweep
//
//  Main window: device table, toolbar, status footer and detail inspector.
//

import IPSweepCore
import SwiftUI

/// The main window's root view.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.showHiddenDevices) private var showHidden = false
    @State private var sortOrder = [KeyPathComparator(\Device.ip)]
    @State private var showInspector = true
    @State private var showNetworkInfo = false
    @State private var portScanTarget: Device?

    private var rows: [Device] {
        model.visibleDevices(showHidden: showHidden).sorted(using: sortOrder)
    }

    var body: some View {
        @Bindable var model = model
        DeviceTable(rows: rows, sortOrder: $sortOrder, portScanTarget: $portScanTarget)
            .safeAreaInset(edge: .bottom, spacing: 0) { StatusFooter() }
            .inspector(isPresented: $showInspector) {
                Group {
                    if model.selection.count == 1, let id = model.selection.first, let device = model.records[id] {
                        DeviceDetailView(device: device, portScanTarget: $portScanTarget)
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
            .alert("IPSweep", isPresented: Binding(get: { model.alertMessage != nil },
                                                   set: { if !$0 { model.alertMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.alertMessage ?? "")
            }
    }

    private var subtitle: String {
        guard let interface = model.selectedInterface else { return "Not connected" }
        let range = model.targetSubnet?.description ?? interface.subnet.description
        return "\(interface.displayName) · \(range)"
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
            .help("Show all, online, offline, unknown or known devices")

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

/// The sortable device table with its context menu.
struct DeviceTable: View {
    @Environment(AppModel.self) private var model
    let rows: [Device]
    @Binding var sortOrder: [KeyPathComparator<Device>]
    @Binding var portScanTarget: Device?

    var body: some View {
        @Bindable var model = model
        Table(rows, selection: $model.selection, sortOrder: $sortOrder) {
            TableColumn("") { device in
                Circle()
                    .fill(device.statusColor)
                    .frame(width: 8, height: 8)
                    .help(device.statusHelp)
            }
            .width(14)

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
                }
            }
            .width(min: 180, ideal: 260)

            TableColumn("IP Address", value: \.ip) { device in
                Text(device.ip.description).monospacedDigit()
            }
            .width(min: 100, ideal: 120)

            TableColumn("MAC Address", value: \.macLabel) { device in
                Text(device.macLabel).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
            }
            .width(min: 120, ideal: 150)

            TableColumn("Manufacturer", value: \.vendorLabel)
                .width(min: 100, ideal: 150)

            TableColumn("Type", value: \.kind.label)
                .width(min: 80, ideal: 110)

            TableColumn("Last Seen", value: \.lastSeen) { device in
                Text(device.isOnline ? "Now" : device.lastSeen.formatted(.relative(presentation: .named)))
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 110)
        }
        .contextMenu(forSelectionType: Device.ID.self) { ids in
            DeviceContextMenu(ids: ids, portScanTarget: $portScanTarget)
        } primaryAction: { ids in
            if let id = ids.first, let device = model.records[id] { model.open(device, scheme: "http") }
        }
        .overlay {
            if rows.isEmpty {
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
}

/// Right-click actions for one or more selected devices.
struct DeviceContextMenu: View {
    @Environment(AppModel.self) private var model
    let ids: Set<Device.ID>
    @Binding var portScanTarget: Device?

    var body: some View {
        let devices = ids.compactMap { model.records[$0] }
        if devices.count == 1, let device = devices.first {
            Button("Open in Browser") { model.open(device, scheme: "http") }
            Button("Scan Ports…") { portScanTarget = device }
            if device.mac != nil { Button("Wake on LAN") { model.wake(device) } }
            Divider()
            Button("Copy IP Address") { copy(device.ip.description) }
            if let mac = device.mac { Button("Copy MAC Address") { copy(mac.description) } }
            Divider()
        }
        let allTrusted = devices.allSatisfy(\.isTrusted)
        Button(allTrusted ? "Mark as Unknown" : "Mark as Known") {
            ids.forEach { id in model.update(id) { $0.isTrusted = !allTrusted } }
        }
        let allHidden = devices.allSatisfy(\.isHidden)
        Button(allHidden ? "Unhide" : "Hide") {
            ids.forEach { id in model.update(id) { $0.isHidden = !allHidden } }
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
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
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
