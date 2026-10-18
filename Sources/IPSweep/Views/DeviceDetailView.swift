//
//  DeviceDetailView.swift
//  IPSweep · IPSweep
//
//  Inspector pane: identity, discovery evidence, annotations and quick actions.
//

import IPSweepCore
import SwiftUI

/// Inspector for one device; edits go straight to ``AppModel`` and are persisted.
struct DeviceDetailView: View {
    @Environment(AppModel.self) private var model
    let device: Device
    @Binding var portScanTarget: Device?

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: device.kind.symbolName)
                        .font(.system(size: 30))
                        .frame(width: 44, height: 44)
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.displayName).font(.headline).lineLimit(2)
                        Text(device.statusHelp).font(.caption).foregroundStyle(.secondary)
                    }
                }
                TextField("Custom name", text: binding(\.customName))
                Toggle("Known device", isOn: Binding(get: { device.isTrusted },
                                                     set: { value in model.update(device.id) { $0.isTrusted = value } }))
                Toggle("Hidden", isOn: Binding(get: { device.isHidden },
                                               set: { value in model.update(device.id) { $0.isHidden = value } }))
            }

            Section("Network") {
                row("IP address", device.ip.description)
                row("MAC address", device.mac?.description)
                row("Manufacturer", device.vendor)
                row("Type", device.kind.label)
                row("Model", device.model)
                row("Hostname", device.hostname)
                row("NetBIOS", device.netbios.map { [$0.name, $0.workgroup].compactMap { $0 }.joined(separator: " · ") })
                if let latency = device.latency, device.reachability == .ping {
                    row("Latency", String(format: "%.1f ms", latency * 1000))
                }
                row("First seen", device.firstSeen.formatted(date: .abbreviated, time: .shortened))
                row("Last seen", device.lastSeen.formatted(date: .abbreviated, time: .shortened))
            }

            if let upnp = device.upnp, upnp != UPnPInfo() {
                Section("UPnP") {
                    row("Name", upnp.friendlyName)
                    row("Manufacturer", upnp.manufacturer)
                    row("Model", upnp.modelName)
                    row("Description", upnp.modelDescription)
                    row("Server", upnp.server)
                }
            }

            if !device.services.isEmpty {
                Section("Bonjour Services") {
                    ForEach(device.services, id: \.self) { service in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(service.name).lineLimit(1)
                            Text("\(service.type) · port \(service.port)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .textSelection(.enabled)
                    }
                }
            }

            Section("Open Ports") {
                if device.openPorts.isEmpty {
                    Text("Not scanned").foregroundStyle(.secondary)
                } else {
                    ForEach(device.openPorts, id: \.self) { port in
                        LabeledContent("\(port)", value: KnownPorts.name(for: port) ?? "")
                    }
                }
                Button("Scan Ports…") { portScanTarget = device }
            }

            Section("Notes") {
                TextEditor(text: binding(\.notes))
                    .frame(minHeight: 60)
                    .font(.body)
            }

            Section("Actions") {
                HStack {
                    Button("Browser") { model.open(device, scheme: "http") }
                    Button("SSH") { model.open(device, scheme: "ssh") }
                    Button("VNC") { model.open(device, scheme: "vnc") }
                    Button("SMB") { model.open(device, scheme: "smb") }
                }
                Button("Wake on LAN") { model.wake(device) }
                    .disabled(device.mac == nil)
                    .help(device.mac == nil ? "The MAC address is unknown" : "Send a magic packet to wake this device")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(label) {
                Text(value).textSelection(.enabled).multilineTextAlignment(.trailing)
            }
        }
    }

    /// Edits an optional annotation, storing nil when the text is cleared.
    private func binding(_ keyPath: WritableKeyPath<Device, String?>) -> Binding<String> {
        Binding(
            get: { device[keyPath: keyPath] ?? "" },
            set: { text in model.update(device.id) { $0[keyPath: keyPath] = text.isEmpty ? nil : text } }
        )
    }
}
