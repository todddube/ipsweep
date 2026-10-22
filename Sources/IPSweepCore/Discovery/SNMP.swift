//
//  SNMP.swift
//  IPSweepCore · IPSweep
//
//  SNMPv1 GET of sysDescr and sysName, which routers, switches and printers answer.
//

import Darwin
import Foundation

/// What a host reports through the SNMP system group.
public struct SNMPInfo: Hashable, Sendable, Codable {
    /// `sysName.0`, usually the administrator-assigned host name.
    public var name: String?
    /// `sysDescr.0`, e.g. `HP ETHERNET MULTI-ENVIRONMENT` or `RouterOS RB4011`.
    public var description: String?

    public init(name: String? = nil, description: String? = nil) {
        self.name = name
        self.description = description
    }
}

/// A tiny SNMPv1 client: one GET for two OIDs per host, over a single UDP socket.
public enum SNMP {
    static let sysDescr: [UInt8] = [0x2B, 6, 1, 2, 1, 1, 1, 0] // 1.3.6.1.2.1.1.1.0
    static let sysName: [UInt8] = [0x2B, 6, 1, 2, 1, 1, 5, 0]  // 1.3.6.1.2.1.1.5.0

    /// Queries every host at once with `community` and waits up to `timeout` for replies.
    public static func query(_ hosts: [IPv4], community: String = "public", timeout: TimeInterval = 1.5,
                             token: CancellationToken = CancellationToken()) -> [IPv4: SNMPInfo] {
        // Community strings are short by convention; a pasted blob would not fit a datagram.
        guard community.utf8.count <= 255 else { return [:] }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [:] }
        defer { close(fd) }
        fd.setNonBlocking()

        let wanted = Set(hosts)
        for (index, host) in hosts.enumerated() {
            if token.isCancelled { break }
            _ = sendDatagram(fd, request(id: Int32(truncatingIfNeeded: index + 1), community: community),
                             to: host, port: 161)
        }

        var results: [IPv4: SNMPInfo] = [:]
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(timeout)
        while !token.isCancelled, results.count < wanted.count, Date() < deadline {
            guard waitReadable(fd, until: deadline) else { continue }
            while let (bytes, from) = receiveDatagram(fd, into: &buffer) {
                if wanted.contains(from), let info = parse(Array(bytes)) { results[from] = info }
            }
        }
        return results
    }

    // MARK: - BER encoding

    /// A GetRequest for sysDescr.0 and sysName.0.
    static func request(id: Int32, community: String) -> [UInt8] {
        let bindings = [sysDescr, sysName].map { tlv(0x30, tlv(0x06, $0) + [0x05, 0x00]) }
        let pdu = tlv(0xA0, integer(id) + integer(0) + integer(0) + tlv(0x30, bindings.flatMap { $0 }))
        return tlv(0x30, integer(0) + tlv(0x04, Array(community.utf8)) + pdu)
    }

    static func integer(_ value: Int32) -> [UInt8] {
        var bytes = withUnsafeBytes(of: value.bigEndian, Array.init)
        // Drop redundant leading bytes while keeping the sign bit intact.
        while bytes.count > 1, (bytes[0] == 0 && bytes[1] & 0x80 == 0) || (bytes[0] == 0xFF && bytes[1] & 0x80 != 0) {
            bytes.removeFirst()
        }
        return tlv(0x02, bytes)
    }

    static func tlv(_ tag: UInt8, _ value: [UInt8]) -> [UInt8] {
        let count = value.count
        let length: [UInt8] = switch count {
        case ..<0x80: [UInt8(count)]
        case ..<0x100: [0x81, UInt8(count)]
        case ..<0x10000: [0x82, UInt8(count >> 8), UInt8(truncatingIfNeeded: count)]
        default: [0x83, UInt8(truncatingIfNeeded: count >> 16), UInt8(truncatingIfNeeded: count >> 8),
                  UInt8(truncatingIfNeeded: count)]
        }
        return [tag] + length + value
    }

    // MARK: - BER decoding

    /// One decoded element: its tag and the byte range of its contents.
    struct Element {
        var tag: UInt8
        var value: Range<Int>
    }

    /// Reads the element starting at `offset`, or nil when the bytes are truncated or malformed.
    static func element(in bytes: [UInt8], at offset: Int) -> Element? {
        guard offset + 2 <= bytes.count else { return nil }
        var cursor = offset + 1
        var length = Int(bytes[cursor])
        cursor += 1
        if length & 0x80 != 0 {
            let octets = length & 0x7F
            guard (1...3).contains(octets), cursor + octets <= bytes.count else { return nil }
            length = bytes[cursor..<cursor + octets].reduce(0) { $0 << 8 | Int($1) }
            cursor += octets
        }
        guard cursor + length <= bytes.count else { return nil }
        return Element(tag: bytes[offset], value: cursor..<cursor + length)
    }

    /// The direct children of a constructed element.
    static func children(of parent: Element, in bytes: [UInt8]) -> [Element] {
        var result: [Element] = []
        var offset = parent.value.lowerBound
        while offset < parent.value.upperBound, let child = element(in: bytes, at: offset),
              child.value.upperBound <= parent.value.upperBound {
            result.append(child)
            offset = child.value.upperBound
        }
        return result
    }

    /// Extracts sysName and sysDescr from a GetResponse; nil unless at least one is present.
    static func parse(_ bytes: [UInt8]) -> SNMPInfo? {
        guard let message = element(in: bytes, at: 0), message.tag == 0x30 else { return nil }
        let top = children(of: message, in: bytes)
        guard top.count == 3, top[2].tag == 0xA2 else { return nil }
        let pdu = children(of: top[2], in: bytes)
        guard pdu.count == 4, pdu[3].tag == 0x30 else { return nil }

        var info = SNMPInfo()
        for binding in children(of: pdu[3], in: bytes) where binding.tag == 0x30 {
            let parts = children(of: binding, in: bytes)
            guard parts.count == 2, parts[0].tag == 0x06, parts[1].tag == 0x04 else { continue }
            let oid = Array(bytes[parts[0].value])
            let text = String(decoding: bytes[parts[1].value], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            guard !text.isEmpty else { continue }
            if oid == sysName { info.name = text }
            if oid == sysDescr { info.description = text }
        }
        return info == SNMPInfo() ? nil : info
    }
}
