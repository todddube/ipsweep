//
//  NameResolution.swift
//  IPSweepCore · IPSweep
//
//  Reverse DNS and NetBIOS node-status lookups for discovered hosts.
//

import Darwin
import Foundation

/// Reverse (PTR) lookups through the system resolver, which includes mDNS for `.local`.
public enum ReverseDNS {
    /// The host's name, or nil when no PTR record exists. Blocks for up to a few seconds.
    public static func hostname(for ip: IPv4) -> String? {
        var sa = ip.socketAddress(port: 0)
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let rc = withUnsafePointer(to: &sa) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host,
                            socklen_t(host.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard rc == 0 else { return nil }
        let name = String(nulTerminated: host).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return name.isEmpty || name == ip.description ? nil : name
    }

    /// Resolves many hosts concurrently, at most `width` lookups at a time.
    public static func hostnames(for hosts: [IPv4], width: Int = 32) async -> [IPv4: String] {
        await withTaskGroup(of: (IPv4, String?).self) { group in
            var iterator = hosts.makeIterator()
            for _ in 0..<width {
                guard let host = iterator.next() else { break }
                group.addTask { (host, await Blocking.run { _ in hostname(for: host) }) }
            }
            var result: [IPv4: String] = [:]
            for await (host, name) in group {
                if let name { result[host] = name }
                if let next = iterator.next() {
                    group.addTask { (next, await Blocking.run { _ in hostname(for: next) }) }
                }
            }
            return result
        }
    }
}

/// What a Windows/Samba host reports in a NetBIOS node-status reply.
public struct NetBIOSInfo: Hashable, Sendable, Codable {
    public var name: String
    public var workgroup: String?
    /// The adapter address Windows reports as the "unit ID"; Samba sends zeros, kept as nil.
    public var mac: MACAddress?
}

/// NetBIOS node-status (NBSTAT) queries on UDP 137, as `nmblookup -A` does.
public enum NetBIOS {
    /// Queries every host at once and waits up to `timeout` for replies.
    public static func query(_ hosts: [IPv4], timeout: TimeInterval = 1.5,
                             token: CancellationToken = CancellationToken()) -> [IPv4: NetBIOSInfo] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [:] }
        defer { close(fd) }
        fd.setNonBlocking()

        let wanted = Set(hosts)
        for (index, host) in hosts.enumerated() {
            _ = sendDatagram(fd, request(transactionID: UInt16(truncatingIfNeeded: index)), to: host, port: 137)
        }

        var results: [IPv4: NetBIOSInfo] = [:]
        var buffer = [UInt8](repeating: 0, count: 1500)
        let deadline = Date().addingTimeInterval(timeout)
        while !token.isCancelled, results.count < wanted.count, Date() < deadline {
            guard waitReadable(fd, until: deadline) else { continue }
            while let (bytes, from) = receiveDatagram(fd, into: &buffer) {
                if wanted.contains(from), let info = parse(Array(bytes)) { results[from] = info }
            }
        }
        return results
    }

    /// A node-status request for the wildcard name `*`.
    static func request(transactionID: UInt16) -> [UInt8] {
        var packet: [UInt8] = [UInt8(transactionID >> 8), UInt8(truncatingIfNeeded: transactionID),
                               0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        packet.append(0x20)
        packet += encodeName("*")
        packet += [0x00, 0x00, 0x21, 0x00, 0x01]
        return packet
    }

    /// RFC 1001 first-level encoding: pad to 16 bytes, then split each byte into two
    /// nibbles offset from 'A'.
    static func encodeName(_ name: String) -> [UInt8] {
        let raw = Array(name.utf8.prefix(16)) + [UInt8](repeating: 0, count: max(0, 16 - name.utf8.count))
        return raw.flatMap { [0x41 + ($0 >> 4), 0x41 + ($0 & 0x0F)] }
    }

    /// Picks the unique workstation name (suffix 0x00) and the group name from the reply.
    static func parse(_ bytes: [UInt8]) -> NetBIOSInfo? {
        guard bytes.count > 12 else { return nil }
        var offset = 12
        // Skip the echoed question name: a compression pointer or length-prefixed labels.
        if bytes[offset] & 0xC0 == 0xC0 {
            offset += 2
        } else {
            while offset < bytes.count, bytes[offset] != 0 { offset += Int(bytes[offset]) + 1 }
            offset += 1
        }
        offset += 10 // type, class, ttl, rdlength
        guard offset < bytes.count else { return nil }
        let count = Int(bytes[offset])
        offset += 1

        var name: String?
        var workgroup: String?
        for _ in 0..<count {
            guard offset + 18 <= bytes.count else { break }
            let label = String(decoding: bytes[offset..<offset + 15], as: UTF8.self)
                .trimmingCharacters(in: .whitespaces.union(.controlCharacters))
            let suffix = bytes[offset + 15]
            let isGroup = bytes[offset + 16] & 0x80 != 0
            if suffix == 0x00, !label.isEmpty {
                if isGroup { workgroup = workgroup ?? label } else { name = name ?? label }
            }
            offset += 18
        }
        guard let name else { return nil }
        var mac: MACAddress?
        if offset + 6 <= bytes.count, let unit = MACAddress(bytes: bytes[offset..<offset + 6]), !unit.isZero {
            mac = unit
        }
        return NetBIOSInfo(name: name, workgroup: workgroup, mac: mac)
    }
}
