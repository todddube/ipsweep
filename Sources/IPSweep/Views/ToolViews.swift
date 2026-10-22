//
//  ToolViews.swift
//  IPSweep · IPSweep
//
//  Ping sheet and the Add Device sheet.
//

import IPSweepCore
import SwiftUI

/// Pings one device once a second and shows each reply with running statistics.
struct PingView: View {
    @Environment(\.dismiss) private var dismiss
    let device: Device

    private struct Reply: Identifiable {
        let id: Int
        let rtt: TimeInterval?
    }

    @State private var replies: [Reply] = []
    @State private var pingTask: Task<Void, Never>?
    /// Requests sent this session; also numbers replies, since `replies` is capped.
    @State private var sent = 0
    @State private var answered = 0
    /// Bumped on every start so a superseded loop can't clear its successor's state.
    @State private var generation = 0
    @State private var failure: String?

    private var received: [TimeInterval] { replies.compactMap(\.rtt) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ping \(device.displayName)").font(.headline)
            Text(device.ip.description).foregroundStyle(.secondary).monospacedDigit()

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow {
                    stat("Sent", "\(sent)")
                    stat("Received", "\(answered)")
                    stat("Loss", sent == 0 ? "—" : String(format: "%.0f%%", 100 * Double(sent - answered) / Double(sent)))
                }
                GridRow {
                    stat("Min", received.min().map(ms) ?? "—")
                    stat("Avg", received.isEmpty ? "—" : ms(received.reduce(0, +) / Double(received.count)))
                    stat("Max", received.max().map(ms) ?? "—")
                }
            }

            ScrollViewReader { proxy in
                List(replies) { reply in
                    HStack {
                        Text("#\(reply.id)").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
                        if let rtt = reply.rtt {
                            Text(ms(rtt)).monospacedDigit().foregroundStyle(Device.latencyColor(rtt))
                        } else {
                            Text("Timed out").foregroundStyle(.secondary)
                        }
                    }
                    .id(reply.id)
                }
                .frame(minHeight: 200)
                .onChange(of: replies.last?.id) {
                    if let last = replies.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }

            if let failure { Text(failure).foregroundStyle(.red).font(.callout) }

            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(pingTask == nil ? "Start" : "Stop") { pingTask == nil ? start() : stop() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear(perform: start)
        .onDisappear(perform: stop)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }

    private func ms(_ seconds: TimeInterval) -> String { String(format: "%.1f ms", seconds * 1000) }

    private func start() {
        guard pingTask == nil else { return }
        failure = nil
        let host = device.ip
        generation += 1
        let current = generation
        pingTask = Task {
            while !Task.isCancelled {
                let began = Date()
                do {
                    let rtt = try await NetworkScanner.ping(host, timeout: 1.0)
                    guard !Task.isCancelled else { break }
                    sent += 1
                    if rtt != nil { answered += 1 }
                    replies.append(Reply(id: sent, rtt: rtt))
                    if replies.count > 1000 { replies.removeFirst() }
                } catch {
                    if generation == current {
                        failure = "Couldn’t send pings: \(error)"
                        pingTask = nil
                    }
                    return
                }
                // One request per second, however quickly the reply came back.
                try? await Task.sleep(for: .seconds(max(0, 1 - Date().timeIntervalSince(began))))
            }
        }
    }

    private func stop() {
        pingTask?.cancel()
        pingTask = nil
    }
}

/// Adds a device by hand: it is pinged on every scan, even outside the scanned ranges.
struct AddDeviceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var ip = ""
    @State private var mac = ""
    @State private var name = ""

    private var parsedIP: IPv4? { IPv4(ip.trimmingCharacters(in: .whitespaces)) }
    private var macIsValid: Bool { mac.trimmingCharacters(in: .whitespaces).isEmpty || MACAddress(mac) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Device").font(.headline)
            Form {
                TextField("IP address", text: $ip, prompt: Text("192.168.1.50"))
                TextField("MAC address", text: $mac, prompt: Text("Optional"))
                TextField("Name", text: $name, prompt: Text("Optional"))
            }
            .formStyle(.grouped)
            Text("Added devices are pinged on every scan. To add many at once, use File ▸ Import Device List….")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    guard let address = parsedIP else { return }
                    let trimmed = name.trimmingCharacters(in: .whitespaces)
                    model.addManualDevices([DeviceListEntry(ip: address, mac: MACAddress(mac),
                                                            name: trimmed.isEmpty ? nil : trimmed)])
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(parsedIP == nil || !macIsValid)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
