//
//  AuxiliaryViews.swift
//  IPSweep · IPSweep
//
//  Menu bar extra, network info popover and the Settings window.
//

import IPSweepCore
import SwiftUI

/// Compact device list shown from the menu bar.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let online = model.allDevices.filter { $0.isOnline && !$0.isHidden }.sorted { $0.ip < $1.ip }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(online.count) devices online").font(.headline)
                Spacer()
                if model.isScanning { ProgressView().controlSize(.small) }
            }
            if let interface = model.selectedInterface {
                Text("\(interface.displayName) · \(interface.subnet.description)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(online) { device in
                        HStack(spacing: 8) {
                            Image(systemName: device.kind.symbolName).frame(width: 18)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(device.displayName).lineLimit(1)
                                Text(device.ip.description).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if model.isNew(device) { Badge(text: "New", tint: .orange) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            model.selection = [device.id]
                            showMainWindow()
                        }
                    }
                }
            }
            .frame(maxHeight: 340)
            Divider()
            HStack {
                Button(model.isScanning ? "Stop" : "Scan Now") { model.isScanning ? model.stop() : model.scan() }
                Spacer()
                Button("Open IPSweep") { showMainWindow() }
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(12)
        .frame(width: 320)
    }

    private func showMainWindow() {
        openWindow(id: "main")
        NSApp.activate()
    }
}

/// Facts about the selected network, plus an opt-in public IP lookup.
struct NetworkInfoView: View {
    @Environment(AppModel.self) private var model
    @State private var publicIP: String?
    @State private var lookingUp = false

    var body: some View {
        Form {
            if let interface = model.selectedInterface {
                LabeledContent("Interface", value: "\(interface.displayName) (\(interface.name))")
                LabeledContent("This Mac", value: interface.address.description)
                LabeledContent("Subnet", value: interface.subnet.description)
                LabeledContent("Netmask", value: interface.subnet.netmask.description)
                LabeledContent("Hosts", value: interface.subnet.hostCount.formatted())
                LabeledContent("Gateway", value: model.gateway?.description ?? "—")
                LabeledContent("MAC address", value: interface.mac?.description ?? "—")
            } else {
                Text("Not connected to a network.")
            }
            LabeledContent("Public IP") {
                if let publicIP {
                    Text(publicIP).textSelection(.enabled)
                } else {
                    Button(lookingUp ? "Looking up…" : "Look Up") { lookup() }
                        .disabled(lookingUp)
                        .help("Asks api.ipify.org for this network’s public address")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func lookup() {
        lookingUp = true
        Task {
            do {
                publicIP = try await PublicIP.lookup()
            } catch {
                publicIP = "Unavailable"
            }
            lookingUp = false
        }
    }
}

/// The Settings window: General, Scanning and Data tabs.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            ScanSettings().tabItem { Label("Scanning", systemImage: "dot.radiowaves.left.and.right") }
            DataSettings().tabItem { Label("Data", systemImage: "externaldrive") }
        }
        .frame(width: 460)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.scanOnLaunch) private var scanOnLaunch = true
    @AppStorage(Preferences.continuousScan) private var continuousScan = false
    @AppStorage(Preferences.scanIntervalMinutes) private var interval = 5
    @AppStorage(Preferences.showMenuBarExtra) private var showMenuBarExtra = true
    @AppStorage(Preferences.notifyNewDevices) private var notifyNewDevices = true
    @AppStorage(Preferences.showHiddenDevices) private var showHidden = false

    var body: some View {
        Form {
            Toggle("Scan when IPSweep opens", isOn: $scanOnLaunch)
            Toggle("Rescan automatically", isOn: $continuousScan)
            Stepper("Every \(interval) minute\(interval == 1 ? "" : "s")", value: $interval, in: 1...120)
                .disabled(!continuousScan)
            Toggle("Notify me about new devices", isOn: $notifyNewDevices)
            Toggle("Show in menu bar", isOn: $showMenuBarExtra)
            Toggle("Show hidden devices", isOn: $showHidden)
        }
        .formStyle(.grouped)
        .onChange(of: continuousScan) { model.updateContinuousScanning() }
        .onChange(of: interval) { model.updateContinuousScanning() }
    }
}

private struct ScanSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.pingTimeout) private var pingTimeout = 1.0
    @AppStorage(Preferences.pingRetries) private var pingRetries = 1
    @AppStorage(Preferences.tcpProbe) private var tcpProbe = true
    @AppStorage(Preferences.resolveNames) private var resolveNames = true
    @AppStorage(Preferences.bonjour) private var bonjour = true
    @AppStorage(Preferences.netbios) private var netbios = true
    @AppStorage(Preferences.upnp) private var upnp = true

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Range") {
                TextField("Custom range", text: $model.customRange, prompt: Text("Interface subnet"))
                Text("Leave empty to scan the selected interface’s subnet, or enter CIDR such as 10.0.1.0/24.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Discovery") {
                Picker("Ping timeout", selection: $pingTimeout) {
                    ForEach([0.5, 1.0, 1.5, 2.0, 3.0], id: \.self) { Text(String(format: "%.1f s", $0)).tag($0) }
                }
                Stepper("Ping retries: \(pingRetries)", value: $pingRetries, in: 0...5)
                Toggle("Confirm silent hosts over TCP", isOn: $tcpProbe)
            }
            Section("Identification") {
                Toggle("Reverse DNS names", isOn: $resolveNames)
                Toggle("Bonjour services", isOn: $bonjour)
                Toggle("NetBIOS (Windows) names", isOn: $netbios)
                Toggle("UPnP device descriptions", isOn: $upnp)
            }
        }
        .formStyle(.grouped)
    }
}

private struct DataSettings: View {
    @Environment(AppModel.self) private var model
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section("Manufacturer Database") {
                LabeledContent("Status", value: model.vendorStatus)
                if let updated = VendorStore.lastUpdated {
                    LabeledContent("Updated", value: updated.formatted(date: .abbreviated, time: .omitted))
                }
                Button("Update Now") { Task { await model.updateVendors() } }
                    .disabled(model.isUpdatingVendors)
                Text("Downloaded from the public IEEE OUI registry.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("History") {
                LabeledContent("Known devices", value: model.records.count.formatted())
                Button("Remove Offline Devices") { model.clearOffline() }
                Button("Forget All Devices…", role: .destructive) { confirmClear = true }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Forget all devices, including names and notes?", isPresented: $confirmClear) {
            Button("Forget All", role: .destructive) { model.remove(Set(model.records.keys)) }
        }
    }
}
