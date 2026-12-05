//
//  IPSweepApp.swift
//  IPSweep · IPSweep
//
//  App entry point: main window, menu bar extra, settings and menu commands.
//

import AppKit
import IPSweepCore
import SwiftUI

@main
struct IPSweepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @AppStorage(Preferences.showMenuBarExtra) private var showMenuBarExtra = true

    var body: some Scene {
        Window("IPSweep", id: "main") {
            ContentView()
                .environment(model)
                .task { model.start() }
        }
        .defaultSize(width: 1100, height: 640)
        .commands { AppCommands(model: model) }

        Window("History", id: "history") {
            HistoryView()
                .environment(model)
        }
        .defaultSize(width: 520, height: 560)

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra(isInserted: $showMenuBarExtra) {
            MenuBarContent()
                .environment(model)
        } label: {
            Label("IPSweep", systemImage: model.isScanning ? "dot.radiowaves.left.and.right" : "network")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Covers the bits SwiftUI's App lifecycle doesn't: regular activation when run unbundled
/// from `swift run`, and raising the open-file limit before any scan.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        ResourceLimits.raiseFileDescriptorLimit()
        if Bundle.main.bundleIdentifier == nil { NSApp.setActivationPolicy(.regular) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        Task { await Notifier.requestAuthorization() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: Preferences.showMenuBarExtra)
    }
}

/// File menu scan/export items, the View menu's layout choice and the Devices menu.
struct AppCommands: Commands {
    let model: AppModel
    @AppStorage(Preferences.deviceViewMode) private var viewMode = DeviceViewMode.list

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About IPSweep") { AboutPanel.show() }
        }
        CommandGroup(replacing: .help) {
            Button("Report an Issue…") { NSWorkspace.shared.open(AboutPanel.issuesURL) }
        }
        CommandGroup(after: .newItem) {
            Button(model.isScanning ? "Stop Scan" : "Scan Now") {
                model.isScanning ? model.stop() : model.scan()
            }
            .keyboardShortcut("r")
            Divider()
            Menu("Export") {
                ForEach(ExportFormat.allCases) { format in
                    Button(format.label) { model.export(model.allDevices.sorted { $0.ip < $1.ip }, as: format) }
                }
                Divider()
                Button("Custom Names and Notes…") { model.exportAnnotations() }
            }
            Menu("Import") {
                Button("Device List…") { model.importDeviceList() }
                Button("Saved Scan (JSON)…") { model.importScan() }
                Button("Custom Names and Notes…") { model.importAnnotations() }
            }
        }
        CommandGroup(before: .toolbar) {
            Picker("Show Devices As", selection: $viewMode) {
                Text("List").tag(DeviceViewMode.list).keyboardShortcut("1")
                Text("Tiles").tag(DeviceViewMode.tiles).keyboardShortcut("2")
            }
            .pickerStyle(.inline)
            Divider()
        }
        CommandMenu("Devices") {
            Button("Mark All Online Devices as Known") { model.trustAllOnline() }
            Button("Mark All Devices as Unknown") { model.clearKnownFlags() }
            Button("Unhide All Devices") { model.unhideAll() }
            Button("Clear All Custom Names") { model.clearCustomNames() }
            Divider()
            Button("Remove Offline Devices") { model.clearOffline() }
            Divider()
            Button("Read MAC Addresses as Administrator…") { model.readMACsWithPrivileges() }
            Button("Update Manufacturer Database") { Task { await model.updateVendors() } }
                .disabled(model.isUpdatingVendors)
        }
    }
}

/// Version and build details from Info.plist, for the About panel and the status bar.
enum AppVersion {
    /// Info.plist value, or nil when missing or left as an unexpanded/empty build placeholder.
    private static func info(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty, !value.hasPrefix("$(") else { return nil }
        return value
    }

    static var version: String? { info("CFBundleShortVersionString") }
    static var build: String? { info("CFBundleVersion") }
    /// Short git hash the app was built from; ends in "-dirty" for uncommitted changes.
    static var commit: String? { info("IPSweepBuildCommit") }
    static var buildDate: Date? { info("IPSweepBuildDate").flatMap { try? Date($0, strategy: .iso8601) } }

    /// "v0.11.0 (3)", or "Development build" when run unbundled from `swift run`.
    static var label: String {
        guard let version else { return "Development build" }
        return build.map { "v\(version) (\($0))" } ?? "v\(version)"
    }

    /// "Commit abc1234 · Built Dec 5, 2026 at 9:30 AM", or nil when neither was stamped.
    static var buildDetails: String? {
        let parts = [commit.map { "Commit \($0)" },
                     buildDate.map { "Built \($0.formatted(date: .abbreviated, time: .shortened))" }]
            .compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The standard About panel with release date, build details, author, licence and an issue-report link.
@MainActor
enum AboutPanel {
    private static func info(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }

    /// Issue tracker from Info.plist, falling back to the repo URL when unbundled (`swift run`).
    static var issuesURL: URL {
        info("IPSweepIssuesURL").flatMap(URL.init(string:)) ?? URL(string: "https://github.com/todddube/ipsweep/issues")!
    }

    static func show() {
        let body = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let plain: [NSAttributedString.Key: Any] = [.font: body, .paragraphStyle: centered,
                                                    .foregroundColor: NSColor.labelColor]
        var lines = ["By Todd Dube"]
        if let details = AppVersion.buildDetails { lines.insert(details, at: 0) }
        if let date = info("IPSweepReleaseDate").flatMap({ try? Date($0, strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }) {
            lines.insert("Released \(date.formatted(date: .long, time: .omitted))", at: 0)
        }
        lines.append("Released under the MIT License")
        let credits = NSMutableAttributedString(string: lines.joined(separator: "\n") + "\n", attributes: plain)
        var link = plain
        link[.link] = issuesURL
        credits.append(NSAttributedString(string: "Report an issue", attributes: link))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate()
    }
}
