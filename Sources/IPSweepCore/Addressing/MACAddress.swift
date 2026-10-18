//
//  MACAddress.swift
//  IPSweepCore · IPSweep
//
//  Ethernet hardware address value type with OUI and randomisation helpers.
//

import Foundation

/// A 48-bit Ethernet (EUI-48) hardware address.
public struct MACAddress: Hashable, Sendable, CustomStringConvertible {
    public let bytes: [UInt8]

    /// Returns `nil` unless exactly six bytes are supplied.
    public init?(bytes: some Collection<UInt8>) {
        guard bytes.count == 6 else { return nil }
        self.bytes = Array(bytes)
    }

    /// Parses `aa:bb:cc:dd:ee:ff`, `aa-bb-…`, `aabb.ccdd.eeff` or 12 bare hex digits.
    ///
    /// Single-digit groups (`0:1b:63:…`) are accepted because `arp -an` prints them that way.
    public init?(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespaces)
        let separators: Set<Character> = [":", "-"]
        var parsed: [UInt8] = []
        if trimmed.contains(where: separators.contains) {
            let groups = trimmed.split(whereSeparator: separators.contains)
            guard groups.count == 6 else { return nil }
            for group in groups {
                guard (1...2).contains(group.count), let byte = UInt8(group, radix: 16) else { return nil }
                parsed.append(byte)
            }
        } else {
            let hex = trimmed.replacingOccurrences(of: ".", with: "")
            guard hex.count == 12 else { return nil }
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
                parsed.append(byte)
                index = next
            }
        }
        self.init(bytes: parsed)
    }

    /// Lowercase colon-separated form, e.g. `a4:83:e7:01:02:03`.
    public var description: String {
        bytes.map { $0.hex2 }.joined(separator: ":")
    }

    /// The 24-bit Organizationally Unique Identifier (first three octets).
    public var oui: UInt32 {
        UInt32(bytes[0]) << 16 | UInt32(bytes[1]) << 8 | UInt32(bytes[2])
    }

    /// Set when the address was not assigned by a manufacturer. Phones and laptops use
    /// these for per-network "private Wi-Fi addresses", so no vendor lookup is possible.
    public var isLocallyAdministered: Bool { bytes[0] & 0x02 != 0 }

    public var isMulticast: Bool { bytes[0] & 0x01 != 0 }
    public var isBroadcast: Bool { bytes.allSatisfy { $0 == 0xFF } }
    public var isZero: Bool { bytes.allSatisfy { $0 == 0 } }
}

extension MACAddress: Codable {
    public init(from decoder: any Decoder) throws {
        let string = try decoder.singleValueContainer().decode(String.self)
        guard let value = MACAddress(string) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Invalid MAC address \(string)"))
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

extension UInt8 {
    /// Two lowercase hex digits.
    var hex2: String {
        let digits = Array("0123456789abcdef")
        return String([digits[Int(self >> 4)], digits[Int(self & 0x0F)]])
    }
}
