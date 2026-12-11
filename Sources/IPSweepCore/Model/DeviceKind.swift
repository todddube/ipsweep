//
//  DeviceKind.swift
//  IPSweepCore · IPSweep
//
//  Device categories and the heuristics that infer one from scan evidence.
//

import Foundation

/// A broad device category, each with an SF Symbol for the table icon.
public enum DeviceKind: String, Sendable, Codable, CaseIterable {
    case router, mac, windowsPC, linux, computer, phone, tablet, watch
    case appleTV, tv, speaker, printer, camera, nas, gameConsole
    case smartHome, iot, accessPoint, networkSwitch, virtualMachine, unknown

    public var label: String {
        switch self {
        case .router: "Router"
        case .mac: "Mac"
        case .windowsPC: "Windows PC"
        case .linux: "Linux"
        case .computer: "Computer"
        case .phone: "Phone"
        case .tablet: "Tablet"
        case .watch: "Watch"
        case .appleTV: "Apple TV"
        case .tv: "TV / Streamer"
        case .speaker: "Speaker"
        case .printer: "Printer"
        case .camera: "Camera"
        case .nas: "Storage"
        case .gameConsole: "Game Console"
        case .smartHome: "Smart Home"
        case .iot: "IoT Device"
        case .accessPoint: "Access Point"
        case .networkSwitch: "Switch"
        case .virtualMachine: "Virtual Machine"
        case .unknown: "Unknown"
        }
    }

    public var symbolName: String {
        switch self {
        case .router: "wifi.router"
        case .mac: "laptopcomputer"
        case .windowsPC: "pc"
        case .linux: "terminal"
        case .computer: "desktopcomputer"
        case .phone: "iphone"
        case .tablet: "ipad"
        case .watch: "applewatch"
        case .appleTV: "appletv"
        case .tv: "tv"
        case .speaker: "hifispeaker"
        case .printer: "printer"
        case .camera: "web.camera"
        case .nas: "externaldrive.connected.to.line.below"
        case .gameConsole: "gamecontroller"
        case .smartHome: "lightbulb"
        case .iot: "sensor"
        case .accessPoint: "antenna.radiowaves.left.and.right"
        case .networkSwitch: "rectangle.connected.to.line.below"
        case .virtualMachine: "square.stack.3d.up"
        case .unknown: "questionmark.circle"
        }
    }
}

/// Infers a ``DeviceKind`` from the evidence a scan gathered.
///
/// Rules run from strongest evidence (an advertised hardware model) to weakest
/// (vendor name alone). They are deliberately simple and easy to extend.
public enum DeviceClassifier {
    public static func classify(_ device: Device) -> DeviceKind {
        if let kind = device.customKind { return kind }
        if device.isGateway { return .router }
        if device.isThisMac { return .mac }

        let types = Set(device.services.map(\.type))
        let model = (device.model ?? "").lowercased()
        let vendor = (device.vendor ?? "").lowercased()

        // 0. Mesh Wi-Fi nodes also advertise Matter and HomeKit (they are Thread border routers),
        //    which would otherwise file them under Smart Home. The gateway node is caught above.
        if vendor.hasPrefix("eero") || types.contains("_eero._tcp") { return .accessPoint }
        let name = [device.hostname, device.bonjourName, device.upnp?.friendlyName,
                    device.upnp?.modelName, device.upnp?.deviceType, device.upnp?.server]
            .compactMap { $0?.lowercased() }.joined(separator: " ")
        let ports = Set(device.openPorts)

        // 1. Hardware model strings (Apple's are unambiguous).
        if let kind = kind(forAppleModel: model) { return kind }

        // 2. Service signatures.
        if types.contains("_mediaremotetv._tcp") { return .appleTV }
        if types.contains("_sonos._tcp") || name.contains("sonos") { return .speaker }
        if !types.isDisjoint(with: ["_ipp._tcp", "_ipps._tcp", "_printer._tcp", "_pdl-datastream._tcp"]) { return .printer }
        if types.contains("_adisk._tcp") || name.contains("synology") || name.contains("diskstation") { return .nas }
        if types.contains("_googlecast._tcp") || types.contains("_androidtvremote2._tcp") || types.contains("_amzn-wplay._tcp") {
            return name.contains("speaker") || name.contains("nest audio") || name.contains("home mini") ? .speaker : .tv
        }
        if !types.isDisjoint(with: ["_hap._tcp", "_homekit._tcp", "_matter._tcp", "_matterc._udp", "_hue._tcp"]) { return .smartHome }
        if device.upnp?.deviceType?.contains("MediaRenderer") == true { return .tv }
        if device.upnp?.deviceType?.contains("InternetGatewayDevice") == true { return .router }
        if let description = device.snmp?.description.map({ $0.lowercased() }), let kind = kind(forSNMP: description) {
            return kind
        }

        // 3. Names and hostnames.
        let nameRules: [(String, DeviceKind)] = [
            ("iphone", .phone), ("ipad", .tablet), ("watch", .watch), ("macbook", .mac),
            ("imac", .mac), ("mac-mini", .mac), ("macmini", .mac), ("mac pro", .mac),
            ("android", .phone), ("galaxy", .phone), ("pixel", .phone), ("printer", .printer),
            ("camera", .camera), ("cam-", .camera), ("doorbell", .camera), ("nas", .nas),
            ("xbox", .gameConsole), ("playstation", .gameConsole), ("ps5", .gameConsole),
            ("nintendo", .gameConsole), ("switch", .gameConsole), ("roku", .tv), ("tv", .tv),
            ("echo", .speaker), ("homepod", .speaker), ("speaker", .speaker),
            ("desktop-", .windowsPC), ("laptop-", .windowsPC), ("raspberrypi", .linux),
            ("ubuntu", .linux), ("router", .router), ("gateway", .router), ("eero", .router),
        ]
        for (needle, kind) in nameRules where name.contains(needle) { return kind }
        if device.netbios != nil || ports.contains(3389) { return .windowsPC }

        // 4. Vendor heuristics.
        let vendorRules: [(String, DeviceKind)] = [
            ("raspberry", .linux), ("vmware", .virtualMachine), ("parallels", .virtualMachine),
            ("qemu", .virtualMachine), ("xensource", .virtualMachine),
            ("sonos", .speaker), ("roku", .tv), ("vizio", .tv), ("lg innotek", .tv),
            ("hp", .printer), ("hewlett", .printer), ("brother", .printer), ("canon", .printer),
            ("epson", .printer), ("seiko epson", .printer), ("lexmark", .printer), ("xerox", .printer),
            ("synology", .nas), ("qnap", .nas), ("western digital", .nas),
            ("hikvision", .camera), ("dahua", .camera), ("axis", .camera), ("wyze", .camera),
            ("ring", .camera), ("arlo", .camera), ("reolink", .camera),
            ("nintendo", .gameConsole), ("sony interactive", .gameConsole),
            ("espressif", .iot), ("tuya", .iot), ("shelly", .smartHome), ("philips lighting", .smartHome),
            ("signify", .smartHome), ("ecobee", .smartHome), ("nest", .smartHome), ("lutron", .smartHome),
            ("ubiquiti", .accessPoint), ("ruckus", .accessPoint), ("aruba", .accessPoint),
            ("netgear", .router), ("tp-link", .router), ("eero", .router), ("asustek", .router),
            ("linksys", .router), ("mikrotik", .router), ("cisco", .router),
            ("amazon", .speaker), ("google", .smartHome),
        ]
        for (needle, kind) in vendorRules where vendor.hasPrefix(needle) || vendor.contains(" \(needle)") {
            return kind
        }

        // 5. Open-port fingerprints.
        if ports.contains(9100) || ports.contains(631) { return .printer }
        if ports.contains(554) { return .camera }
        if ports.contains(62078) { return .phone } // iOS lockdownd sync port
        if ports.contains(445) || ports.contains(139) { return .windowsPC }
        if ports.contains(22) { return .linux }

        if vendor.hasPrefix("apple") {
            return types.contains("_companion-link._tcp") ? .phone : .computer
        }
        if vendor.contains("samsung") || vendor.contains("motorola") || vendor.contains("oneplus") { return .phone }
        if vendor.contains("intel") || vendor.contains("dell") || vendor.contains("lenovo") || vendor.contains("micro-star") {
            return .computer
        }
        return .unknown
    }

    /// Maps an SNMP `sysDescr`, which network gear and printers fill in reliably.
    static func kind(forSNMP description: String) -> DeviceKind? {
        let rules: [(String, DeviceKind)] = [
            ("printer", .printer), ("laserjet", .printer), ("officejet", .printer), ("jetdirect", .printer),
            ("brother nc-", .printer), ("ricoh", .printer), ("kyocera", .printer), ("xerox", .printer),
            ("switch", .networkSwitch), ("procurve", .networkSwitch),
            ("routeros", .router), ("edgeos", .router), ("openwrt", .router), ("pfsense", .router),
            ("router", .router), ("airos", .accessPoint), ("access point", .accessPoint),
            ("synology", .nas), ("diskstation", .nas), ("qnap", .nas),
            ("windows", .windowsPC), ("linux", .linux),
        ]
        return rules.first { description.contains($0.0) }?.1
    }

    /// Maps Apple model identifiers (`iPhone15,2`, `MacBookAir10,1`, `AudioAccessory5,1`).
    static func kind(forAppleModel model: String) -> DeviceKind? {
        guard !model.isEmpty else { return nil }
        let prefixes: [(String, DeviceKind)] = [
            ("iphone", .phone), ("ipad", .tablet), ("watch", .watch), ("appletv", .appleTV),
            ("audioaccessory", .speaker), ("macbook", .mac), ("imac", .mac), ("macmini", .mac),
            ("macpro", .mac), ("mac", .mac), ("airport", .router),
        ]
        return prefixes.first { model.hasPrefix($0.0) }?.1
    }
}
