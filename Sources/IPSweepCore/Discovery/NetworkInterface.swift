//
//  NetworkInterface.swift
//  IPSweepCore · IPSweep
//
//  Enumerates the Mac's active IPv4 interfaces and the subnets they can scan.
//

import Darwin
import Foundation
import SystemConfiguration

/// An active IPv4 interface on this Mac, such as `en0` on Wi-Fi.
public struct NetworkInterface: Hashable, Sendable, Identifiable {
    public var id: String { name }
    /// BSD name, e.g. `en0`.
    public let name: String
    /// Localised service name from System Settings, e.g. "Wi-Fi".
    public let displayName: String
    public let address: IPv4
    public let subnet: IPv4Subnet
    public let mac: MACAddress?
    public let index: UInt32

    public init(name: String, displayName: String, address: IPv4, subnet: IPv4Subnet,
                mac: MACAddress?, index: UInt32) {
        self.name = name
        self.displayName = displayName
        self.address = address
        self.subnet = subnet
        self.mac = mac
        self.index = index
    }

    /// Interfaces that are up, broadcast-capable and have a routable IPv4 subnet.
    ///
    /// Point-to-point links (VPN `utun`, `ppp`) and /32 host routes are skipped because
    /// there is no neighbouring subnet to sweep. `en0` sorts first since it is
    /// almost always the primary Wi-Fi or Ethernet port.
    public static func current() -> [NetworkInterface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        var macs: [String: MACAddress] = [:]
        var candidates: [(name: String, address: IPv4, netmask: IPv4)] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = entry.pointee
            guard let sa = ifa.ifa_addr else { continue }
            let name = String(cString: ifa.ifa_name)
            switch Int32(sa.pointee.sa_family) {
            case AF_LINK:
                if let mac = linkAddress(sa) { macs[name] = mac }
            case AF_INET:
                let flags = Int32(ifa.ifa_flags)
                guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0,
                      flags & IFF_LOOPBACK == 0, flags & IFF_POINTOPOINT == 0,
                      let maskPtr = ifa.ifa_netmask else { continue }
                candidates.append((name, ipv4(sa), ipv4(maskPtr)))
            default:
                continue
            }
        }

        let names = serviceNames()
        return candidates.compactMap { candidate -> NetworkInterface? in
            let subnet = IPv4Subnet(address: candidate.address, netmask: candidate.netmask)
            guard subnet.prefixLength < 32 else { return nil }
            return NetworkInterface(name: candidate.name,
                                    displayName: names[candidate.name] ?? candidate.name,
                                    address: candidate.address, subnet: subnet,
                                    mac: hardwareAddress(macs[candidate.name], name: candidate.name),
                                    index: if_nametoindex(candidate.name))
        }
        .sorted { lhs, rhs in
            if (lhs.name == "en0") != (rhs.name == "en0") { return lhs.name == "en0" }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Replaces the redacted `02:00:00:00:00:00` placeholder with the real address when possible.
    private static func hardwareAddress(_ reported: MACAddress?, name: String) -> MACAddress? {
        let placeholder = MACAddress("02:00:00:00:00:00")
        guard reported == nil || reported == placeholder else { return reported }
        let fromTool = RoutingTable.hardwareAddress(ofInterface: name)
        return fromTool == placeholder ? nil : fromTool
    }

    private static func ipv4(_ sa: UnsafeMutablePointer<sockaddr>) -> IPv4 {
        sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { IPv4(inAddr: $0.pointee.sin_addr) }
    }

    private static func linkAddress(_ sa: UnsafeMutablePointer<sockaddr>) -> MACAddress? {
        let length = Int(sa.pointee.sa_len)
        let bytes = [UInt8](UnsafeRawBufferPointer(start: sa, count: max(length, 8)))
        return SocketAddressParser.linkLayerAddress(bytes)
    }

    /// Maps BSD names to the user-facing names shown in System Settings.
    private static func serviceNames() -> [String: String] {
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return [:] }
        var result: [String: String] = [:]
        for interface in all {
            guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String?,
                  let display = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String? else { continue }
            result[bsd] = display
        }
        return result
    }
}

/// Decodes raw `sockaddr` byte layouts returned by `getifaddrs` and routing sysctls.
enum SocketAddressParser {
    /// Extracts a 6-byte hardware address from a `sockaddr_dl`, or nil when absent or incomplete.
    static func linkLayerAddress(_ bytes: [UInt8]) -> MACAddress? {
        // sockaddr_dl: len, family, index(2), type, nlen, alen, slen, data[nlen + alen …]
        guard bytes.count >= 8, Int32(bytes[1]) == AF_LINK else { return nil }
        let nameLength = Int(bytes[5])
        let addressLength = Int(bytes[6])
        let start = 8 + nameLength
        guard addressLength == 6, bytes.count >= start + 6 else { return nil }
        return MACAddress(bytes: bytes[start..<start + 6])
    }

    /// Formats the address in a `sockaddr_in6`, dropping the KAME scope ID that the kernel
    /// embeds in bytes 2–3 of link-local (`fe80::/10`) routing entries.
    static func ipv6Address(_ bytes: [UInt8]) -> String? {
        guard bytes.count >= 24, Int32(bytes[1]) == AF_INET6 else { return nil }
        var raw = Array(bytes[8..<24])
        if raw[0] == 0xFE, raw[1] & 0xC0 == 0x80 { raw[2] = 0; raw[3] = 0 }
        var address = in6_addr()
        withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: raw) }
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &address, &text, socklen_t(text.count)) != nil else { return nil }
        return String(nulTerminated: text)
    }

    /// Extracts the address from a `sockaddr_in`. Routing messages may truncate the
    /// trailing zero bytes of masks, so short buffers are zero-padded.
    static func ipv4Address(_ bytes: [UInt8]) -> IPv4? {
        guard bytes.count >= 2 else { return nil }
        guard bytes[0] == 0 || Int32(bytes[1]) == AF_INET else { return nil }
        let padded = bytes + [UInt8](repeating: 0, count: max(0, 8 - bytes.count))
        return IPv4(padded[4], padded[5], padded[6], padded[7])
    }
}
