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
    static let customRange = "customRange"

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
        ])
    }
}
