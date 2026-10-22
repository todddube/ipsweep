//
//  RoutingTable.swift
//  IPSweepCore · IPSweep
//
//  Reads the kernel ARP cache and default gateway through the PF_ROUTE sysctl.
//

import Darwin
import Foundation

/// One resolved neighbour from the kernel ARP cache.
public struct ARPEntry: Hashable, Sendable {
    public let ip: IPv4
    public let mac: MACAddress
    public let interfaceIndex: UInt16
    /// Static entries (`arp -s`) never expire.
    public let isPermanent: Bool
}

/// Read-only access to the routing table, without spawning `arp` or `netstat`.
public enum RoutingTable {
    /// Every complete ARP entry, skipping incomplete, broadcast and multicast rows.
    ///
    /// Recent macOS releases hide link-layer rows from processes that lack Apple's
    /// restricted `com.apple.developer.networking.topology-observation` entitlement, and
    /// `arp` spawned by such a process is filtered too. Both paths are still tried because
    /// either works on older systems or when run as root; callers should expect `[]`.
    public static func arpEntries() -> [ARPEntry] {
        let entries = arpEntriesFromSysctl()
        return entries.isEmpty ? parseARPOutput(runTool("/usr/sbin/arp", ["-an"]) ?? "") : entries
    }

    static func arpEntriesFromSysctl() -> [ARPEntry] {
        messages(flags: RTF_LLINFO).compactMap { message -> ARPEntry? in
            guard let dst = message.addresses[Int(RTAX_DST)],
                  let ip = SocketAddressParser.ipv4Address(dst),
                  let gw = message.addresses[Int(RTAX_GATEWAY)],
                  let mac = SocketAddressParser.linkLayerAddress(gw),
                  !mac.isBroadcast, !mac.isMulticast, !mac.isZero else { return nil }
            return ARPEntry(ip: ip, mac: mac, interfaceIndex: message.interfaceIndex,
                            isPermanent: message.expire == 0)
        }
    }

    /// IPv6 neighbours from the NDP cache, as (hardware address, IPv6 text) pairs.
    ///
    /// Subject to the same link-layer redaction as ``arpEntries()``; expect `[]` when hidden.
    public static func ndpEntries() -> [(mac: MACAddress, address: String)] {
        messages(flags: RTF_LLINFO, family: AF_INET6).compactMap { message -> (mac: MACAddress, address: String)? in
            guard let dst = message.addresses[Int(RTAX_DST)],
                  let address = SocketAddressParser.ipv6Address(dst),
                  let gw = message.addresses[Int(RTAX_GATEWAY)],
                  let mac = SocketAddressParser.linkLayerAddress(gw),
                  !mac.isBroadcast, !mac.isMulticast, !mac.isZero else { return nil }
            return (mac, address)
        }
    }

    /// The IPv4 default gateway, preferring the one on `interfaceIndex` when given.
    public static func defaultGateway(interfaceIndex: UInt32? = nil) -> IPv4? {
        let gateways = defaultGateways()
        if let index = interfaceIndex, let match = gateways.first(where: { UInt32($0.interfaceIndex) == index }) {
            return match.ip
        }
        return gateways.first?.ip
    }

    /// Every IPv4 default route's gateway with the interface it leaves through.
    public static func defaultGateways() -> [(ip: IPv4, interfaceIndex: UInt16)] {
        messages(flags: RTF_GATEWAY).compactMap { message -> (ip: IPv4, interfaceIndex: UInt16)? in
            guard let dst = message.addresses[Int(RTAX_DST)],
                  SocketAddressParser.ipv4Address(dst) == IPv4(0),
                  let gw = message.addresses[Int(RTAX_GATEWAY)],
                  let ip = SocketAddressParser.ipv4Address(gw), ip != IPv4(0) else { return nil }
            // A default route has an all-zero (often zero-length) netmask; anything else
            // is a more specific route that happens to start at 0.0.0.0.
            if let mask = message.addresses[Int(RTAX_NETMASK)],
               let value = SocketAddressParser.ipv4Address(mask), value != IPv4(0) { return nil }
            return (ip, message.interfaceIndex)
        }
    }

    /// The interface's hardware address from `ifconfig`, for when `getifaddrs` returns the
    /// redacted placeholder `02:00:00:00:00:00` that recent macOS hands unprivileged callers.
    public static func hardwareAddress(ofInterface name: String) -> MACAddress? {
        guard let output = runTool("/sbin/ifconfig", [name]) else { return nil }
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ")
            if fields.first?.trimmingCharacters(in: .whitespaces) == "ether", fields.count >= 2 {
                return MACAddress(String(fields[1]))
            }
        }
        return nil
    }

    // MARK: - arp(8) fallback

    /// Parses `arp -an` lines like `? (192.168.1.1) at f8:bb:bf:fc:ab:52 on en0 ifscope [ethernet]`.
    public static func parseARPOutput(_ output: String) -> [ARPEntry] {
        output.split(whereSeparator: \.isNewline).compactMap { line -> ARPEntry? in
            let fields = line.split(separator: " ").map(String.init)
            guard let open = fields.firstIndex(where: { $0.hasPrefix("(") }),
                  let ip = IPv4(fields[open].trimmingCharacters(in: CharacterSet(charactersIn: "()"))),
                  let at = fields.firstIndex(of: "at"), at + 1 < fields.count,
                  let mac = MACAddress(fields[at + 1]),
                  !mac.isBroadcast, !mac.isMulticast, !mac.isZero else { return nil }
            var index: UInt32 = 0
            if let on = fields.firstIndex(of: "on"), on + 1 < fields.count {
                index = if_nametoindex(fields[on + 1])
            }
            return ARPEntry(ip: ip, mac: mac, interfaceIndex: UInt16(truncatingIfNeeded: index),
                            isPermanent: fields.contains("permanent"))
        }
    }

    /// Runs a system tool and returns its stdout, or nil if it could not be launched.
    static func runTool(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        // Read before waiting so a large table can't fill the pipe and deadlock the child.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Parsing

    /// One routing message: header fields plus its trailing sockaddrs.
    struct Message {
        var flags: Int32
        var interfaceIndex: UInt16
        var expire: Int
        /// Raw sockaddr bytes keyed by `RTAX_*` index.
        var addresses: [Int: [UInt8]]
    }

    /// Dumps the routing table entries matching `flags` (`RTF_LLINFO`, `RTF_GATEWAY`).
    static func messages(flags: Int32, family: Int32 = AF_INET) -> [Message] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, family, NET_RT_FLAGS, flags]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return [] }
        // The table can grow between the size probe and the read; leave headroom.
        length += length / 4 + 1024
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return [] }
        return parse(Array(buffer.prefix(length)))
    }

    /// Splits a sysctl dump into `rt_msghdr` records and their trailing sockaddrs.
    static func parse(_ buffer: [UInt8]) -> [Message] {
        let headerSize = MemoryLayout<rt_msghdr>.size
        var result: [Message] = []
        var offset = 0
        while offset + headerSize <= buffer.count {
            let header = buffer.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self)
            }
            let messageLength = Int(header.rtm_msglen)
            guard messageLength >= headerSize, offset + messageLength <= buffer.count else { break }

            var addresses: [Int: [UInt8]] = [:]
            var cursor = offset + headerSize
            let end = offset + messageLength
            for index in 0..<Int(RTAX_MAX) where header.rtm_addrs & (1 << Int32(index)) != 0 {
                guard cursor < end else { break }
                let saLength = Int(buffer[cursor])
                let take = min(max(saLength, 1), end - cursor)
                addresses[index] = Array(buffer[cursor..<cursor + take])
                // Sockaddrs are padded to 4-byte boundaries; a zero length still occupies 4.
                cursor += saLength == 0 ? 4 : (saLength + 3) & ~3
            }
            result.append(Message(flags: header.rtm_flags, interfaceIndex: header.rtm_index,
                                  expire: Int(header.rtm_rmx.rmx_expire), addresses: addresses))
            offset += messageLength
        }
        return result
    }
}
