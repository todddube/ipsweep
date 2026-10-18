//
//  ICMPPinger.swift
//  IPSweepCore · IPSweep
//
//  Unprivileged ICMP echo sweep over a single datagram socket.
//

import Darwin
import Foundation

/// Sends ICMP echo requests to many hosts at once and collects round-trip times.
///
/// macOS allows `SOCK_DGRAM` + `IPPROTO_ICMP` without root, so no helper tool is needed.
/// One socket serves the whole sweep: requests are paced out while replies are drained,
/// and each reply is matched by a magic payload so stray pings from other apps are ignored.
public enum ICMPPinger {
    static let magic: [UInt8] = Array("IPSWEEP!".utf8)

    /// Pings every target once.
    ///
    /// - Parameters:
    ///   - targets: Hosts to ping. Duplicates are ignored.
    ///   - timeout: How long to keep listening after the last request is sent.
    ///   - sendInterval: Pause between requests, so a large subnet doesn't flood the ARP queue.
    ///   - token: Checked between sends and while draining replies, to stop early.
    /// - Returns: Round-trip time in seconds for every host that replied.
    /// - Throws: ``SocketError`` when the ICMP socket cannot be created.
    public static func sweep(_ targets: [IPv4], timeout: TimeInterval = 1.0,
                             sendInterval: TimeInterval = 0.002,
                             token: CancellationToken = CancellationToken()) throws -> [IPv4: TimeInterval] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { throw SocketError.create(errno) }
        defer { close(fd) }
        fd.setNonBlocking()
        fd.setOption(SOL_SOCKET, SO_RCVBUF, 1 << 20)

        let identifier = UInt16(truncatingIfNeeded: getpid())
        var sentAt: [IPv4: Date] = [:]
        var replies: [IPv4: TimeInterval] = [:]
        var buffer = [UInt8](repeating: 0, count: 2048)

        func drain(until deadline: Date) {
            while !token.isCancelled, replies.count < sentAt.count, Date() < deadline {
                guard waitReadable(fd, until: deadline) else { continue }
                while let (bytes, from) = receiveDatagram(fd, into: &buffer) {
                    guard let start = sentAt[from], replies[from] == nil,
                          isEchoReply(bytes) else { continue }
                    replies[from] = Date().timeIntervalSince(start)
                }
            }
        }

        for (index, host) in targets.enumerated() where sentAt[host] == nil {
            if token.isCancelled { break }
            let packet = echoRequest(identifier: identifier, sequence: UInt16(truncatingIfNeeded: index))
            sentAt[host] = Date()
            if sendDatagram(fd, packet, to: host, port: 0) < 0, errno == ENOBUFS {
                // The interface queue is full: back off briefly and retry once.
                usleep(20_000)
                sentAt[host] = Date()
                _ = sendDatagram(fd, packet, to: host, port: 0)
            }
            // Other send errors (EHOSTDOWN after a failed ARP) just mean no reply will come.
            drain(until: Date().addingTimeInterval(sendInterval))
        }
        drain(until: Date().addingTimeInterval(timeout))
        return replies
    }

    /// Builds an echo request carrying the sweep's magic marker, padded to 24 bytes.
    static func echoRequest(identifier: UInt16, sequence: UInt16) -> [UInt8] {
        var packet: [UInt8] = [8, 0, 0, 0,
                               UInt8(identifier >> 8), UInt8(truncatingIfNeeded: identifier),
                               UInt8(sequence >> 8), UInt8(truncatingIfNeeded: sequence)]
        packet += magic
        packet += [UInt8](repeating: 0, count: 8)
        let sum = checksum(packet)
        packet[2] = UInt8(sum >> 8)
        packet[3] = UInt8(truncatingIfNeeded: sum)
        return packet
    }

    /// True for an ICMP echo reply carrying our magic. macOS delivers the IPv4 header
    /// ahead of the ICMP message on datagram sockets, so skip it when present.
    static func isEchoReply(_ bytes: ArraySlice<UInt8>) -> Bool {
        var icmp = bytes
        if let first = bytes.first, first >> 4 == 4 {
            let headerLength = Int(first & 0x0F) * 4
            guard bytes.count > headerLength else { return false }
            icmp = bytes.dropFirst(headerLength)
        }
        guard icmp.count >= 8 + magic.count, icmp.first == 0 else { return false }
        let payload = icmp.dropFirst(8).prefix(magic.count)
        return Array(payload) == magic
    }

    /// RFC 1071 one's-complement Internet checksum.
    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var index = 0
        while index + 1 < bytes.count {
            sum += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
            index += 2
        }
        if index < bytes.count { sum += UInt32(bytes[index]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(truncatingIfNeeded: sum)
    }
}
