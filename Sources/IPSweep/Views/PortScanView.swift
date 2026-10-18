//
//  PortScanView.swift
//  IPSweep · IPSweep
//
//  Sheet that runs a TCP port scan against one device and lists open services.
//

import IPSweepCore
import SwiftUI

/// Port-scan sheet; open ports found by a completed scan are saved to the device.
struct PortScanView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let device: Device

    @State private var profile: PortProfile = .common
    @State private var customPorts = "22, 80, 443, 8000-8100"
    @State private var progress: Double = 0
    @State private var openPorts: [UInt16] = []
    @State private var scanTask: Task<Void, Never>?
    @State private var finished = false

    private var isScanning: Bool { scanTask != nil }

    private var ports: [UInt16] {
        profile == .custom ? KnownPorts.parse(customPorts) : profile.ports
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Scan Ports on \(device.displayName)").font(.headline)
            Text(device.ip.description).foregroundStyle(.secondary).monospacedDigit()

            Picker("Ports", selection: $profile) {
                ForEach(PortProfile.allCases) { Text($0.label).tag($0) }
            }
            .disabled(isScanning)
            if profile == .custom {
                TextField("e.g. 22, 80, 8000-8100", text: $customPorts)
                    .disabled(isScanning)
            }

            if isScanning || finished {
                ProgressView(value: progress) {
                    Text(isScanning ? "Scanning \(ports.count.formatted()) ports…"
                                    : "\(openPorts.count) open of \(ports.count.formatted()) scanned")
                }
            }

            List(openPorts, id: \.self) { port in
                HStack {
                    Text("\(port)").monospacedDigit().frame(width: 60, alignment: .leading)
                    Text(KnownPorts.name(for: port) ?? "Unknown service").foregroundStyle(.secondary)
                    Spacer()
                    if let scheme = scheme(for: port) {
                        Button("Open") { model.open(device, scheme: scheme, port: port) }
                    }
                }
            }
            .frame(minHeight: 180)
            .overlay {
                if openPorts.isEmpty && finished { Text("No open ports found.").foregroundStyle(.secondary) }
            }

            HStack {
                Spacer()
                Button("Close") {
                    scanTask?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(isScanning ? "Stop" : "Scan") { isScanning ? scanTask?.cancel() : start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(ports.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onDisappear { scanTask?.cancel() }
    }

    private func start() {
        let ports = ports
        let host = device.ip
        let id = device.id
        openPorts = []
        progress = 0
        finished = false
        scanTask = Task {
            let (updates, continuation) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
            let work = Task.detached {
                defer { continuation.finish() }
                return await NetworkScanner.scanPorts(ports, on: host) { continuation.yield($0) }
            }
            for await value in updates { progress = value }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            openPorts = result
            finished = true
            scanTask = nil
            if !Task.isCancelled {
                model.update(id) { device in
                    device.openPorts = result
                    device.kind = DeviceClassifier.classify(device)
                }
            }
        }
    }

    private func scheme(for port: UInt16) -> String? {
        switch port {
        case 80, 8000, 8008, 8080, 8123, 9000, 3000, 5000, 32400: "http"
        case 443, 5001, 8443, 9443: "https"
        case 22: "ssh"
        case 5900: "vnc"
        case 445: "smb"
        case 548: "afp"
        default: nil
        }
    }
}
