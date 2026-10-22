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

/// File menu scan/export items and the Devices menu.
struct AppCommands: Commands {
    let model: AppModel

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

/// The standard About panel with release date, author, licence and an issue-report link.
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
