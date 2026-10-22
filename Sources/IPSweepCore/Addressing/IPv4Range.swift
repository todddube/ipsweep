//
//  IPv4Range.swift
//  IPSweepCore · IPSweep
//
//  Inclusive IPv4 address ranges, the unit a scan sweeps.
//

import Foundation

/// An inclusive run of IPv4 addresses, such as `10.0.1.20-10.0.1.80`.
public struct IPv4Range: Hashable, Sendable, Codable, CustomStringConvertible {
    public let lower: IPv4
    public let upper: IPv4

    /// Builds the range between two addresses, in whichever order they are given.
    public init(_ a: IPv4, _ b: IPv4) {
        lower = min(a, b)
        upper = max(a, b)
    }

    private enum CodingKeys: String, CodingKey { case lower, upper }

    /// Decodes through the ordering initializer so a swapped pair can't make ``count`` trap.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try container.decode(IPv4.self, forKey: .lower), try container.decode(IPv4.self, forKey: .upper))
    }

    /// The subnet's scannable hosts: network and broadcast are left out except for /31 and /32.
    public init(_ subnet: IPv4Subnet) {
        switch subnet.prefixLength {
        case 31, 32: self.init(subnet.network, subnet.broadcast)
        default: self.init(IPv4(subnet.network.raw + 1), IPv4(subnet.broadcast.raw - 1))
        }
    }

    /// Parses `a.b.c.d/n`, `a.b.c.d-e.f.g.h`, the short form `a.b.c.d-h` (last octet only)
    /// or a single address.
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.contains("/") {
            guard let subnet = IPv4Subnet(cidr: trimmed) else { return nil }
            self.init(subnet)
            return
        }
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = parts.first, let start = IPv4(first) else { return nil }
        switch parts.count {
        case 1:
            self.init(start, start)
        case 2:
            if let end = IPv4(parts[1]) {
                self.init(start, end)
            } else if let last = UInt8(parts[1]) {
                self.init(start, IPv4(start.raw & 0xFFFF_FF00 | UInt32(last)))
            } else {
                return nil
            }
        default:
            return nil
        }
    }

    public var count: Int { Int(upper.raw - lower.raw) + 1 }

    /// Every address in ascending order. Check ``count`` first: a /8 is 16 million entries.
    public var hosts: [IPv4] { (lower.raw...upper.raw).map(IPv4.init) }

    public func contains(_ address: IPv4) -> Bool { (lower...upper).contains(address) }

    /// CIDR form when the range is exactly a subnet's hosts, otherwise `lower-upper`.
    public var description: String {
        if lower == upper { return lower.description }
        let size = UInt32(clamping: count + 2)
        if lower.raw > 0, count < 1 << 31, size.nonzeroBitCount == 1, (lower.raw - 1) & (size - 1) == 0 {
            let prefix = 32 - size.trailingZeroBitCount
            return "\(IPv4(lower.raw - 1))/\(prefix)"
        }
        return "\(lower)-\(upper)"
    }
}

extension Array where Element == IPv4Range {
    /// Total addresses across the ranges, counting overlaps once per range.
    public var hostCount: Int { reduce(0) { $0 + $1.count } }

    public func contains(_ address: IPv4) -> Bool { contains { $0.contains(address) } }

    /// The distinct addresses of every range, in ascending order.
    public var hosts: [IPv4] { Set(flatMap(\.hosts)).sorted() }
}
