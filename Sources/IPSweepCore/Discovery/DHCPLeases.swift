//
//  DHCPLeases.swift
//  IPSweepCore · IPSweep
//
//  Reads bootpd's lease file, which names clients when this Mac shares its connection.
//

import Foundation

/// One client lease handed out by macOS's built-in DHCP server (Internet Sharing).
public struct DHCPLease: Hashable, Sendable {
    public let ip: IPv4
    public let mac: MACAddress?
    public let name: String?
}

/// `/var/db/dhcpd_leases`, written by `bootpd` when Internet Sharing is on.
public enum DHCPLeases {
    public static let path = "/var/db/dhcpd_leases"

    /// Current leases, or `[]` when the file doesn't exist (the usual case).
    public static func read(path: String = DHCPLeases.path) -> [DHCPLease] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return parse(text)
    }

    /// Parses `{ name=… ip_address=… hw_address=1,aa:bb:… lease=0x… }` blocks.
    static func parse(_ text: String) -> [DHCPLease] {
        var leases: [DHCPLease] = []
        var fields: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == "{" {
                fields = [:]
            } else if line == "}" {
                if let ip = fields["ip_address"].flatMap(IPv4.init) {
                    // hw_address is "<hardware type>,<address>"; type 1 is Ethernet.
                    let mac = fields["hw_address"].flatMap { value in
                        value.split(separator: ",", maxSplits: 1).last.flatMap { MACAddress(String($0)) }
                    }
                    let name = fields["name"].flatMap { $0.isEmpty ? nil : $0 }
                    leases.append(DHCPLease(ip: ip, mac: mac, name: name))
                }
                fields = [:]
            } else if let equals = line.firstIndex(of: "=") {
                fields[String(line[..<equals])] = String(line[line.index(after: equals)...])
            }
        }
        return leases
    }
}
