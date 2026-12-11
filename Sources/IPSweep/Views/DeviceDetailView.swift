//
//  DeviceDetailView.swift
//  IPSweep · IPSweep
//
//  Inspector pane (identity, evidence, annotations, actions) and the Edit Details sheet.
//

import IPSweepCore
import SwiftUI

/// Inspector for one device; edits go straight to ``AppModel`` and are persisted.
struct DeviceDetailView: View {
    @Environment(AppModel.self) private var model
    let device: Device
    @Binding var portScanTarget: Device?
    @Binding var pingTarget: Device?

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
                NameField(device: device)
                    .id(device.id)
                Picker("Type", selection: Binding(get: { device.customKind },
                                                  set: { model.setKind($0, for: device.id) })) {
                    KindPickerOptions(detected: device.detectedKind)
                }
                TextField("Location", text: binding(\.location), prompt: Text("e.g. Office"))
                Toggle("Known device", isOn: Binding(get: { device.isTrusted },
                                                     set: { value in model.update(device.id) { $0.isTrusted = value } }))
                Toggle("Watch arrivals and departures", isOn: Binding(get: { device.isWatched },
                                                                      set: { value in model.update(device.id) { $0.isWatched = value } }))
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
                ForEach(Array(device.ipv6.enumerated()), id: \.offset) { index, address in
                    row(index == 0 ? "IPv6" : "", address)
                }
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

            if let snmp = device.snmp {
                Section("SNMP") {
                    row("Name", snmp.name)
                    row("Description", snmp.description)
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

            let recent = model.events(for: device.id).prefix(8)
            if !recent.isEmpty {
                Section("Recent Activity") {
                    ForEach(recent) { event in
                        LabeledContent(event.kind == .left ? "Left" : event.kind == .joined ? "Arrived" : "First seen",
                                       value: event.date.formatted(date: .abbreviated, time: .shortened))
                    }
                }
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
                Button("Ping…") { pingTarget = device }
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

    /// Edits an optional annotation, storing nil when the text is cleared or only whitespace.
    private func binding(_ keyPath: WritableKeyPath<Device, String?>) -> Binding<String> {
        Binding(
            get: { device[keyPath: keyPath] ?? "" },
            set: { text in
                model.update(device.id) {
                    $0[keyPath: keyPath] = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
                }
            }
        )
    }
}

/// The inspector's Name field, starting from the name the device shows now so it can be edited
/// in place. Keeps its own text so clearing the field doesn't snap the detected name back in.
private struct NameField: View {
    @Environment(AppModel.self) private var model
    let device: Device
    @State private var text: String

    /// Seeds the text here rather than in onAppear, which would count as an edit and could
    /// rewrite a saved name just because the device was selected.
    init(device: Device) {
        self.device = device
        _text = State(initialValue: device.customName ?? device.detectedName)
    }

    var body: some View {
        TextField("Name", text: $text)
            .onChange(of: text) {
                let name = Device.customName(from: text, detected: device.detectedName)
                if name != device.customName { model.update(device.id) { $0.customName = name } }
            }
            // A rename from the Edit Details sheet or a names import.
            .onChange(of: device.customName) {
                if Device.customName(from: text, detected: device.detectedName) != device.customName {
                    text = device.customName ?? device.detectedName
                }
            }
            // A scan found a better name while the field still shows the old detected one.
            .onChange(of: device.detectedName) { old, new in
                if device.customName == nil, text == old { text = new }
            }
    }
}

/// The Type picker's choices: "Automatic" (showing what was detected) and then every type.
private struct KindPickerOptions: View {
    let detected: DeviceKind

    var body: some View {
        Text("Automatic (\(detected.label))").tag(DeviceKind?.none)
        Divider()
        ForEach(DeviceKind.allCases.sorted { $0.label < $1.label }, id: \.self) { kind in
            Label(kind.label, systemImage: kind.symbolName).tag(Optional(kind))
        }
    }
}

/// Rename / Edit Details, opened from a device's context menu. Changes apply on Save.
struct DeviceEditSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let device: Device
    @State private var name = ""
    @State private var kind: DeviceKind?
    @State private var location = ""
    @State private var notes = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: (kind ?? device.detectedKind).symbolName)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Edit Details").font(.headline)
                    Text([device.ip.description, device.mac?.description, device.vendor].compactMap { $0 }
                        .joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding([.horizontal, .top], 20)

            Form {
                TextField("Name", text: $name)
                    .focused($nameFocused)
                Picker("Type", selection: $kind) {
                    KindPickerOptions(detected: device.detectedKind)
                }
                TextField("Location", text: $location, prompt: Text("e.g. Office"))
                TextField("Notes", text: $notes, prompt: Text("Model, owner, purchase date…"), axis: .vertical)
                    .lineLimit(3...8)
            }
            .formStyle(.grouped)

            HStack {
                Text("Saved on this Mac and kept across scans, matched by MAC address.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 440)
        .onAppear {
            name = device.customName ?? device.detectedName
            kind = device.customKind
            location = device.location ?? ""
            notes = device.notes ?? ""
            nameFocused = true
        }
    }

    private func save() {
        func clean(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        model.update(device.id) { record in
            record.customName = Device.customName(from: name, detected: record.detectedName)
            record.location = clean(location)
            record.notes = clean(notes)
        }
        if kind != device.customKind { model.setKind(kind, for: device.id) }
        dismiss()
    }
}
