//
//  IPv4.swift
//  IPSweepCore · IPSweep
//
//  IPv4 address and subnet value types used throughout the scanner.
//

import Darwin

/// An IPv4 address stored in host byte order so it sorts and iterates numerically.
public struct IPv4: Hashable, Comparable, Sendable, CustomStringConvertible {
    /// The address in host byte order (`10.0.0.1` is `0x0A000001`).
    public var raw: UInt32

    public init(_ raw: UInt32) {
        self.raw = raw
    }

    public init(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) {
        raw = UInt32(a) << 24 | UInt32(b) << 16 | UInt32(c) << 8 | UInt32(d)
    }

    /// Parses dotted-quad notation; returns `nil` for anything `inet_pton` rejects.
    public init?(_ string: String) {
        var addr = in_addr()
        guard inet_pton(AF_INET, string, &addr) == 1 else { return nil }
        self.init(inAddr: addr)
    }

    public init(inAddr: in_addr) {
        raw = UInt32(bigEndian: inAddr.s_addr)
    }

    /// The address in network byte order, ready for a `sockaddr_in`.
    public var inAddr: in_addr {
        in_addr(s_addr: raw.bigEndian)
    }

    public var octets: [UInt8] {
        [UInt8(raw >> 24), UInt8(truncatingIfNeeded: raw >> 16),
         UInt8(truncatingIfNeeded: raw >> 8), UInt8(truncatingIfNeeded: raw)]
    }

    public var description: String {
        octets.map(String.init).joined(separator: ".")
    }

    /// `169.254.0.0/16`, the self-assigned range used when DHCP fails.
    public var isLinkLocal: Bool { raw >> 16 == 0xA9FE }

    /// RFC 1918 private ranges plus link-local; used to keep outbound fetches on the LAN.
    public var isPrivate: Bool {
        raw >> 24 == 10 || raw >> 20 == 0xAC1 || raw >> 16 == 0xC0A8 || isLinkLocal
    }

    /// A `sockaddr_in` for this address and `port` (host byte order).
    public func socketAddress(port: UInt16) -> sockaddr_in {
        var sa = sockaddr_in()
        sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sa.sin_family = sa_family_t(AF_INET)
        sa.sin_port = port.bigEndian
        sa.sin_addr = inAddr
        return sa
    }

    public static func < (lhs: IPv4, rhs: IPv4) -> Bool { lhs.raw < rhs.raw }
}

extension IPv4: Codable {
    public init(from decoder: any Decoder) throws {
        let string = try decoder.singleValueContainer().decode(String.self)
        guard let value = IPv4(string) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Invalid IPv4 address \(string)"))
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// An IPv4 network in CIDR form, such as `192.168.1.0/24`.
public struct IPv4Subnet: Hashable, Sendable, CustomStringConvertible, Codable {
    /// The network address (host bits cleared).
    public let network: IPv4
    public let prefixLength: Int

    /// Builds the subnet containing `address`; `prefixLength` is clamped to 0...32.
    public init(address: IPv4, prefixLength: Int) {
        let prefix = min(max(prefixLength, 0), 32)
        self.prefixLength = prefix
        network = IPv4(address.raw & Self.mask(prefix))
    }

    /// Builds the subnet from an address and a dotted netmask; non-contiguous masks
    /// are treated by their leading one-bits.
    public init(address: IPv4, netmask: IPv4) {
        self.init(address: address, prefixLength: (~netmask.raw).leadingZeroBitCount)
    }

    /// Parses `a.b.c.d/n`; a bare address is treated as `/32`.
    public init?(cidr: String) {
        let parts = cidr.split(separator: "/", omittingEmptySubsequences: false)
        guard let first = parts.first, let address = IPv4(String(first)) else { return nil }
        var prefix = 32
        if parts.count == 2 {
            guard let value = Int(parts[1]), (0...32).contains(value) else { return nil }
            prefix = value
        } else if parts.count > 2 {
            return nil
        }
        self.init(address: address, prefixLength: prefix)
    }

    public var netmask: IPv4 { IPv4(Self.mask(prefixLength)) }
    public var broadcast: IPv4 { IPv4(network.raw | ~Self.mask(prefixLength)) }

    /// Number of scannable hosts: excludes network and broadcast except for /31 and /32.
    public var hostCount: Int {
        switch prefixLength {
        case 32: 1
        case 31: 2
        default: (1 << (32 - prefixLength)) - 2
        }
    }

    /// Every scannable host address in ascending order.
    public var hosts: [IPv4] {
        switch prefixLength {
        case 32: return [network]
        case 31: return [network, broadcast]
        default:
            return (network.raw + 1 ..< broadcast.raw).map(IPv4.init)
        }
    }

    public func contains(_ address: IPv4) -> Bool {
        address.raw & Self.mask(prefixLength) == network.raw
    }

    public var description: String { "\(network)/\(prefixLength)" }

    private enum CodingKeys: String, CodingKey { case network, prefixLength }

    /// Decodes through the clamping initializer so a corrupt prefix can't trap in `mask`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(address: try container.decode(IPv4.self, forKey: .network),
                  prefixLength: try container.decode(Int.self, forKey: .prefixLength))
    }

    private static func mask(_ prefix: Int) -> UInt32 {
        prefix == 0 ? 0 : ~UInt32(0) << UInt32(32 - prefix)
    }
}
