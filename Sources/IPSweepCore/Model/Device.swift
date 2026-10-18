//
//  Device.swift
//  IPSweepCore · IPSweep
//
//  The discovered-device record that scans produce and the app persists.
//

import Foundation

/// How a host proved it was present during the last scan.
public enum Reachability: String, Sendable, Codable {
    /// Answered an ICMP echo.
    case ping
    /// Ignored ping but completed or refused a TCP connection.
    case tcp
    /// Only seen in the ARP cache: it answered ARP but firewalls everything else.
    case arp
    /// Not seen in the most recent scan.
    case offline
}

/// Everything known about one host on the LAN.
///
/// Identity is the MAC address when known, since DHCP can move a device between IPs;
/// otherwise the IP. User annotations (name, notes, trust) ride along so they persist.
public struct Device: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    public var ip: IPv4
    public var mac: MACAddress?
    public var vendor: String?
    public var hostname: String?
    public var netbios: NetBIOSInfo?
    public var services: [BonjourService] = []
    public var upnp: UPnPInfo?
    public var openPorts: [UInt16] = []
    public var latency: TimeInterval?
    public var reachability: Reachability = .offline
    public var kind: DeviceKind = .unknown
    public var isGateway = false
    public var isThisMac = false
    public var firstSeen: Date
    public var lastSeen: Date

    // MARK: User annotations

    public var customName: String?
    public var notes: String?
    /// The user has marked this device as known; new-device alerts skip it.
    public var isTrusted = false
    /// Hidden devices are left out of the table unless "Show Hidden Devices" is on.
    public var isHidden = false

    public init(ip: IPv4, mac: MACAddress?, seen: Date = Date()) {
        self.id = Device.identifier(ip: ip, mac: mac)
        self.ip = ip
        self.mac = mac
        self.firstSeen = seen
        self.lastSeen = seen
    }

    /// The stable record key: `mac:…` when the hardware address is known, otherwise `ip:…`.
    public static func identifier(ip: IPv4, mac: MACAddress?) -> String {
        mac.map { "mac:\($0)" } ?? "ip:\(ip)"
    }

    public var isOnline: Bool { reachability != .offline }

    /// The best available name, from most to least specific.
    public var displayName: String {
        if let customName, !customName.isEmpty { return customName }
        if let name = bonjourName { return name }
        if let name = upnp?.friendlyName { return name }
        if let name = netbios?.name { return name }
        if let hostname { return Device.shortHostname(hostname) }
        if let vendor { return "\(vendor) device" }
        return ip.description
    }

    /// The user-facing Bonjour instance name, preferring services that name the
    /// machine itself rather than a sub-feature ("Mac (2)" from `_rfb._tcp`, etc.).
    public var bonjourName: String? {
        let preferred = ["_device-info._tcp", "_companion-link._tcp", "_airplay._tcp",
                         "_smb._tcp", "_googlecast._tcp", "_ipp._tcp", "_hap._tcp"]
        for type in preferred {
            if let match = services.first(where: { $0.type == type && !Device.isOpaqueIdentifier($0.name) }) {
                // Google Cast instance names are opaque IDs; the friendly name is in TXT "fn".
                if type == "_googlecast._tcp" { return match.txt["fn"] ?? match.name }
                return match.name
            }
        }
        return services.first(where: {
            !$0.type.hasPrefix("_sleep-proxy") && !$0.type.hasPrefix("_raop") && !Device.isOpaqueIdentifier($0.name)
        })?.name
    }

    /// True for machine IDs some devices use as instance names (UUIDs, long hex strings
    /// such as `6DEAD620C697EBE7-0271519D62B1`), which make worse labels than a vendor name.
    static func isOpaqueIdentifier(_ name: String) -> Bool {
        let compact = name.filter { $0 != "-" && $0 != ":" }
        return compact.count >= 12 && !name.contains(" ") && compact.allSatisfy(\.isHexDigit)
    }

    /// The hardware model advertised over Bonjour (`model=MacBookPro18,3`) or UPnP.
    public var model: String? {
        for service in services {
            if let model = service.txt["model"] ?? service.txt["md"] ?? service.txt["am"], !model.isEmpty {
                return model
            }
        }
        return upnp?.modelName
    }

    /// A hardware address the device advertised about itself, for when the ARP table is
    /// unavailable: AirPlay's `deviceid` TXT key, RAOP's `AABBCCDDEEFF@Name` instance
    /// names, or the NetBIOS unit ID.
    ///
    /// Current Apple and LG firmware randomise these identifiers, so only
    /// manufacturer-assigned unicast addresses are accepted; anything else would show a
    /// made-up MAC and a bogus "Private address" vendor.
    public var advertisedMAC: MACAddress? {
        var candidates: [MACAddress?] = []
        for service in services {
            candidates.append(service.txt["deviceid"].flatMap(MACAddress.init))
            if service.type == "_raop._tcp", let at = service.name.firstIndex(of: "@") {
                candidates.append(MACAddress(String(service.name[..<at])))
            }
        }
        candidates.append(netbios?.mac)
        return candidates.lazy.compactMap { $0 }.first { !$0.isLocallyAdministered && !$0.isMulticast }
    }


    /// Strips `.local`, `.lan` and router-appended search domains from a reverse-DNS name.
    static func shortHostname(_ name: String) -> String {
        name.split(separator: ".").first.map(String.init) ?? name
    }

    /// Folds a fresh observation into this record, keeping annotations and first-seen time.
    public mutating func merge(observation other: Device) {
        ip = other.ip
        mac = other.mac ?? mac
        vendor = other.vendor ?? vendor
        hostname = other.hostname ?? hostname
        netbios = other.netbios ?? netbios
        if !other.services.isEmpty { services = other.services }
        upnp = other.upnp ?? upnp
        if !other.openPorts.isEmpty { openPorts = other.openPorts }
        latency = other.latency
        reachability = other.reachability
        kind = other.kind == .unknown ? kind : other.kind
        isGateway = other.isGateway
        isThisMac = other.isThisMac
        lastSeen = max(lastSeen, other.lastSeen)
    }
}
