//
//  SystemServices.swift
//  IPSweep · IPSweep
//
//  Thin wrappers over notifications, privileged ARP reads and public-IP lookup.
//

import AppKit
import Foundation
import IPSweepCore
import UserNotifications

/// Posts "new device" alerts through Notification Center.
enum Notifier {
    static func requestAuthorization() async {
        // Denial just means alerts don't appear; there is nothing else to do with the error.
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    /// Posts one notification summarising `devices`; does nothing for an empty list.
    static func announce(_ devices: [Device]) {
        // UNUserNotificationCenter raises an exception in an unbundled process (`swift run`).
        guard !devices.isEmpty, Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        if devices.count == 1, let device = devices.first {
            content.title = "New device on your network"
            content.body = "\(device.displayName) · \(device.ip)" + (device.vendor.map { " · \($0)" } ?? "")
        } else {
            content.title = "\(devices.count) new devices on your network"
            content.body = devices.prefix(4).map(\.displayName).joined(separator: ", ")
        }
        post(content)
    }

    /// Posts one notification for watched (or, if enabled, any) devices coming and going.
    static func announce(arrivals: [Device], departures: [Device]) {
        guard !(arrivals.isEmpty && departures.isEmpty), Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        func names(_ devices: [Device]) -> String {
            devices.prefix(4).map(\.displayName).joined(separator: ", ") + (devices.count > 4 ? "…" : "")
        }
        switch (arrivals.count, departures.count) {
        case (1, 0): content.title = "\(arrivals[0].displayName) is back online"
        case (_, 0): content.title = "\(arrivals.count) watched devices are back online"
        case (0, 1): content.title = "\(departures[0].displayName) left the network"
        case (0, _): content.title = "\(departures.count) devices left the network"
        default: content.title = "Devices came and went"
        }
        content.body = [arrivals.isEmpty ? nil : "Arrived: \(names(arrivals))",
                        departures.isEmpty ? nil : "Left: \(names(departures))"]
            .compactMap { $0 }.joined(separator: "\n")
        post(content)
    }

    private static func post(_ content: UNMutableNotificationContent) {
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

/// Reads the ARP table as root after an administrator prompt.
///
/// macOS hides neighbour MAC addresses from apps without Apple's restricted
/// topology-observation entitlement, so this is the only way a locally built app can
/// see them. The command is fixed and takes no user input.
enum PrivilegedARP {
    enum Failure: LocalizedError {
        case cancelled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .cancelled: "Cancelled."
            case .failed(let message): message
            }
        }
    }

    /// Blocks while the authentication dialog is up; NSAppleScript must run on the main thread.
    @MainActor
    static func read() throws -> [ARPEntry] {
        let source = "do shell script \"/usr/sbin/arp -an\" with administrator privileges"
        var errorInfo: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&errorInfo)
        guard let output = result?.stringValue else {
            if (errorInfo?[NSAppleScript.errorNumber] as? Int) == -128 { throw Failure.cancelled }
            throw Failure.failed(errorInfo?[NSAppleScript.errorMessage] as? String ?? "Could not read the ARP table.")
        }
        return RoutingTable.parseARPOutput(output)
    }
}

/// Looks up the network's public address, only when the user asks.
enum PublicIP {
    /// Asks api.ipify.org for the public address; throws if the reply isn't an IP address.
    static func lookup() async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.ipify.org")!, timeoutInterval: 5)
        request.setValue("text/plain", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.data(for: request)
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard IPv4(text) != nil || text.contains(":") else { throw URLError(.cannotParseResponse) }
        return text
    }
}
