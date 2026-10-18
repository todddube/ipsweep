//
//  KnownPorts.swift
//  IPSweepCore · IPSweep
//
//  Well-known TCP port names and the port lists used by scan profiles.
//

/// A named set of ports for the port scanner.
public enum PortProfile: String, CaseIterable, Sendable, Identifiable {
    case common, wellKnown, full, custom

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .common: "Common services"
        case .wellKnown: "Well-known (1–1024)"
        case .full: "All ports (1–65535)"
        case .custom: "Custom…"
        }
    }

    /// Ports for this profile; `custom` returns an empty list (the caller supplies it).
    public var ports: [UInt16] {
        switch self {
        case .common: KnownPorts.common
        case .wellKnown: Array(1...1024)
        case .full: Array(1...65535)
        case .custom: []
        }
    }
}

/// Port names and the fixed port lists used by discovery and the port scanner.
public enum KnownPorts {
    /// IANA service names for the ports users most often care about on a LAN.
    public static let names: [UInt16: String] = [
        20: "FTP data", 21: "FTP", 22: "SSH", 23: "Telnet", 25: "SMTP", 53: "DNS",
        67: "DHCP", 80: "HTTP", 88: "Kerberos", 110: "POP3", 111: "RPC", 123: "NTP",
        135: "MS RPC", 139: "NetBIOS", 143: "IMAP", 161: "SNMP", 389: "LDAP", 443: "HTTPS",
        445: "SMB", 465: "SMTPS", 515: "LPD", 548: "AFP", 554: "RTSP", 587: "Submission",
        631: "IPP", 853: "DNS over TLS", 873: "rsync", 993: "IMAPS", 995: "POP3S",
        1080: "SOCKS", 1194: "OpenVPN", 1400: "Sonos", 1433: "MS SQL", 1883: "MQTT",
        1900: "UPnP", 2049: "NFS", 3000: "Dev server", 3306: "MySQL", 3389: "RDP",
        3689: "DAAP", 5000: "UPnP / AirPlay", 5001: "Synology DSM", 5353: "mDNS",
        5432: "PostgreSQL", 5900: "VNC", 6379: "Redis", 7000: "AirPlay", 8000: "HTTP alt",
        8008: "HTTP alt", 8009: "Chromecast", 8080: "HTTP proxy", 8123: "Home Assistant",
        8443: "HTTPS alt", 8883: "MQTT TLS", 9000: "HTTP alt", 9100: "JetDirect",
        9443: "HTTPS alt", 10000: "Webmin", 32400: "Plex", 49152: "UPnP",
        62078: "iOS sync",
    ]

    /// The default quick port scan.
    public static let common: [UInt16] = names.keys.sorted()

    /// Ports tried during discovery for hosts that ignore ping, picked because nearly
    /// every device type answers (or actively refuses) at least one of them.
    public static let liveness: [UInt16] = [80, 443, 22, 445, 62078, 8080]

    public static func name(for port: UInt16) -> String? { names[port] }

    /// Parses "22, 80, 8000-8100" into a sorted, de-duplicated port list.
    public static func parse(_ text: String) -> [UInt16] {
        var ports = Set<UInt16>()
        for token in text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }) {
            let bounds = token.split(separator: "-").compactMap { UInt16($0) }
            if bounds.count == 2, bounds[0] > 0, bounds[0] <= bounds[1] {
                ports.formUnion(bounds[0]...bounds[1])
            } else if bounds.count == 1, bounds[0] > 0, !token.contains("-") {
                ports.insert(bounds[0])
            }
        }
        return ports.sorted()
    }
}
