//
//  Preferences.swift
//  IPSweep · IPSweep
//
//  UserDefaults keys and defaults shared by the settings UI and the app model.
//

import Foundation

/// Keys for `@AppStorage` and `UserDefaults`, with their default values registered at launch.
enum Preferences {
    static let scanOnLaunch = "scanOnLaunch"
    static let continuousScan = "continuousScan"
    static let scanIntervalMinutes = "scanIntervalMinutes"
    static let showMenuBarExtra = "showMenuBarExtra"
    static let notifyNewDevices = "notifyNewDevices"
    static let showHiddenDevices = "showHiddenDevices"
    static let pingTimeout = "pingTimeout"
    static let pingRetries = "pingRetries"
    static let tcpProbe = "tcpProbe"
    static let resolveNames = "resolveNames"
    static let bonjour = "bonjour"
    static let netbios = "netbios"
    static let upnp = "upnp"
    static let selectedInterface = "selectedInterface"
    /// Legacy single custom range; migrated into ``scanSegments`` on first launch.
    static let customRange = "customRange"
    static let scanSegments = "scanSegments"
    static let includeLocalSubnet = "includeLocalSubnet"
    static let snmp = "snmp"
    static let snmpCommunity = "snmpCommunity"
    static let dhcpLeases = "dhcpLeases"
    static let ipv6 = "ipv6"
    static let notifyWatched = "notifyWatched"
    static let notifyDepartures = "notifyDepartures"
    static let showDockBadge = "showDockBadge"
    static let historyDays = "historyDays"
    static let saveReports = "saveReports"
    static let reportFolder = "reportFolder"
    static let reportFormat = "reportFormat"
    static let reportOverwrite = "reportOverwrite"
    static let columnCustomization = "columnCustomization"
    /// ``DeviceViewMode`` raw value for the main window.
    static let deviceViewMode = "deviceViewMode"
    /// Seconds between live ping rounds in the main window.
    static let liveRefreshSeconds = "liveRefreshSeconds"
    /// When a cached registry (stale or incomplete) last triggered an automatic refresh;
    /// throttles retries for missing refinement files to once a day.
    static let vendorRefreshAttempt = "vendorRefreshAttempt"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            scanOnLaunch: true,
            continuousScan: false,
            scanIntervalMinutes: 5,
            showMenuBarExtra: true,
            notifyNewDevices: true,
            showHiddenDevices: false,
            pingTimeout: 1.0,
            pingRetries: 1,
            tcpProbe: true,
            resolveNames: true,
            bonjour: true,
            netbios: true,
            upnp: true,
            includeLocalSubnet: true,
            snmp: true,
            snmpCommunity: "public",
            dhcpLeases: true,
            ipv6: true,
            notifyWatched: true,
            notifyDepartures: false,
            showDockBadge: true,
            historyDays: 90,
            saveReports: false,
            reportFormat: "html",
            reportOverwrite: true,
            deviceViewMode: DeviceViewMode.list.rawValue,
            liveRefreshSeconds: 5,
        ])
    }
}
