//
//  NetworkScanner.swift
//  IPSweepCore · IPSweep
//
//  Orchestrates a full subnet scan: liveness sweep, ARP, name and service discovery.
//

import Foundation
import SystemConfiguration

/// Tunables for one scan.
public struct ScanOptions: Sendable {
    public var interface: NetworkInterface
    /// Address ranges to sweep; defaults to the interface's subnet.
    public var ranges: [IPv4Range]
    /// Single hosts swept on top of `ranges`, such as devices the user added by hand.
    public var extraHosts: [IPv4] = []
    public var pingTimeout: TimeInterval = 1.0
    /// Extra ping rounds for hosts that missed the first; phones in power-save often do.
    public var pingRetries = 1
    /// Try TCP connects on ``KnownPorts/liveness`` for hosts that ignored ping.
    public var tcpProbe = true
    public var resolveNames = true
    public var bonjour = true
    public var netbios = true
    public var upnp = true
    public var snmp = true
    public var snmpCommunity = "public"
    /// Fill names and MACs from this Mac's DHCP server leases (Internet Sharing).
    public var dhcpLeases = true
    /// Attach IPv6 addresses from the neighbour cache to devices with a known MAC.
    public var ipv6 = true
    /// Hard cap on hosts swept, so a /16 doesn't turn into a 65k-host scan by accident.
    public var maxHosts = 4096

    public init(interface: NetworkInterface, subnet: IPv4Subnet? = nil) {
        self.init(interface: interface, ranges: [IPv4Range(subnet ?? interface.subnet)])
    }

    public init(interface: NetworkInterface, ranges: [IPv4Range]) {
        self.interface = interface
        self.ranges = ranges
    }

    /// True for addresses this scan covers, so absent devices in scope can be marked offline.
    public func covers(_ address: IPv4) -> Bool {
        ranges.contains(address) || extraHosts.contains(address)
    }
}

/// Coarse scan stages, reported with progress so the UI can show what is happening.
public enum ScanPhase: String, Sendable {
    case sweeping = "Pinging hosts"
    case probing = "Probing silent hosts"
    case resolving = "Resolving names"
    case discovering = "Discovering services"
    case querying = "Querying SNMP"
    case finished = "Finished"
}

/// Progress callbacks emitted while a scan runs.
public enum ScanEvent: Sendable {
    case progress(ScanPhase, Double)
    /// The current set of live devices; sent after liveness and again after enrichment.
    case snapshot([Device])
}

/// Reasons a scan refuses to start.
public enum ScanError: Error, LocalizedError {
    case subnetTooLarge(Int, limit: Int)

    public var errorDescription: String? {
        switch self {
        case .subnetTooLarge(let count, let limit):
            "That range has \(count) hosts; the limit is \(limit). Choose a smaller range."
        }
    }
}

/// Runs scans. Stateless apart from the vendor table, so one instance can be reused.
public struct NetworkScanner: Sendable {
    public var vendors: VendorDatabase

    public init(vendors: VendorDatabase = VendorDatabase()) {
        self.vendors = vendors
    }

    /// Scans the subnet in `options` and returns every live device.
    ///
    /// Bonjour and SSDP listen in the background while the ICMP sweep runs, so their
    /// fixed listening windows overlap the sweep instead of adding to it.
    /// Cancelling the calling task stops every stage promptly.
    public func scan(_ options: ScanOptions,
                     onEvent: @escaping @Sendable (ScanEvent) -> Void = { _ in }) async throws -> [Device] {
        // Check the count before materialising `hosts`: a typed-in /0 would allocate 16 GB.
        let rangeCount = options.ranges.hostCount
        guard rangeCount <= options.maxHosts else {
            throw ScanError.subnetTooLarge(rangeCount, limit: options.maxHosts)
        }
        let hosts = Array(Set(options.ranges.hosts + options.extraHosts)).sorted()
        let started = Date()

        async let bonjourResults = options.bonjour
            ? BonjourBrowser().discover(duration: 4) : [:]
        async let ssdpResults = options.upnp
            ? Blocking.run { [address = options.interface.address] in SSDP.search(timeout: 3, interface: address, token: $0) } : [:]

        // 1. ICMP sweep, with retries for the hosts that stayed quiet.
        onEvent(.progress(.sweeping, 0))
        var alive: [IPv4: (Reachability, TimeInterval?)] = [:]
        var remaining = hosts
        for round in 0...max(0, options.pingRetries) where !remaining.isEmpty {
            try Task.checkCancellation()
            let timeout = options.pingTimeout
            let targets = remaining
            let replies = try await Blocking.run { token in
                Result { try ICMPPinger.sweep(targets, timeout: timeout, token: token) }
            }.get()
            for (host, rtt) in replies { alive[host] = (.ping, rtt) }
            remaining = remaining.filter { alive[$0] == nil }
            onEvent(.progress(.sweeping, Double(round + 1) / Double(max(0, options.pingRetries) + 1)))
        }

        // 2. Hosts that answered ARP (our pings forced resolution) but not ICMP.
        let arp = RoutingTable.arpEntries().filter { options.covers($0.ip) }
        var macs = Dictionary(arp.map { ($0.ip, $0.mac) }, uniquingKeysWith: { first, _ in first })
        macs[options.interface.address] = options.interface.mac
        let leases = options.dhcpLeases ? DHCPLeases.read().filter { options.covers($0.ip) } : []
        // Kept apart from `macs`: bootpd never prunes the file, so a lease proves nothing
        // about liveness. It only fills in the MAC of a host that answered.
        let leaseMACs = Dictionary(leases.compactMap { lease in lease.mac.map { (lease.ip, $0) } },
                                   uniquingKeysWith: { _, last in last })

        if options.tcpProbe, !remaining.isEmpty {
            try Task.checkCancellation()
            onEvent(.progress(.probing, 0))
            // Probing every silent address is slow on big subnets, so only hosts with an
            // ARP entry are confirmed over TCP; the rest are almost certainly empty. With no
            // ARP rows for the range (the table is hidden from this process, or the range is
            // off-link) there is nothing to filter on, so a /24-sized range is probed in full.
            let candidates = arp.isEmpty && remaining.count <= 512
                ? remaining : remaining.filter { macs[$0] != nil }
            let endpoints = candidates.flatMap { host in KnownPorts.liveness.map { Endpoint(host: host, port: $0) } }
            let total = Double(max(endpoints.count, 1))
            let results = await Blocking.run {
                TCPProber.probe(endpoints, timeout: 0.8, token: $0) { onEvent(.progress(.probing, Double($0) / total)) }
            }
            for (endpoint, state) in results where state != .filtered && alive[endpoint.host] == nil {
                alive[endpoint.host] = (.tcp, nil)
            }
        }
        for host in remaining where alive[host] == nil && macs[host] != nil {
            alive[host] = (.arp, nil)
        }
        if options.covers(options.interface.address) {
            alive[options.interface.address] = alive[options.interface.address] ?? (.ping, 0)
        }

        let gateway = RoutingTable.defaultGateway(interfaceIndex: options.interface.index)
        var devices: [IPv4: Device] = [:]
        for (ip, state) in alive {
            let mac = macs[ip] ?? leaseMACs[ip]
            var device = Device(ip: ip, mac: mac, seen: started)
            device.reachability = state.0
            device.latency = state.1
            device.vendor = mac.flatMap(vendors.vendor(for:))
            device.isGateway = ip == gateway
            device.isThisMac = ip == options.interface.address
            if device.isThisMac {
                device.hostname = SCDynamicStoreCopyComputerName(nil, nil) as String?
            }
            device.kind = DeviceClassifier.classify(device)
            devices[ip] = device
        }
        onEvent(.snapshot(devices.values.sorted { $0.ip < $1.ip }))

        // 3. Names: reverse DNS and NetBIOS in parallel.
        try Task.checkCancellation()
        onEvent(.progress(.resolving, 0))
        let liveHosts = devices.keys.sorted()
        async let dnsNames = options.resolveNames ? ReverseDNS.hostnames(for: liveHosts) : [:]
        async let netbiosNames = options.netbios
            ? Blocking.run { NetBIOS.query(liveHosts, token: $0) } : [:]
        let (dns, nb) = await (dnsNames, netbiosNames)
        for (ip, name) in dns where devices[ip]?.isThisMac == false { devices[ip]?.hostname = name }
        for (ip, info) in nb { devices[ip]?.netbios = info }
        for lease in leases where devices[lease.ip]?.hostname == nil { devices[lease.ip]?.hostname = lease.name }

        if options.snmp {
            try Task.checkCancellation()
            onEvent(.progress(.querying, 0))
            let community = options.snmpCommunity
            let snmp = await Blocking.run { SNMP.query(liveHosts, community: community, token: $0) }
            for (ip, info) in snmp { devices[ip]?.snmp = info }
        }

        // 4. Services: Bonjour and UPnP (started at the top, usually done by now).
        try Task.checkCancellation()
        onEvent(.progress(.discovering, 0))
        let (bonjour, ssdp) = await (bonjourResults, ssdpResults)
        for (ip, services) in bonjour where devices[ip] != nil {
            devices[ip]?.services = services.sorted { ($0.type, $0.name) < ($1.type, $1.name) }
        }
        let upnp = await withTaskGroup(of: (IPv4, UPnPInfo).self) { group in
            for (ip, response) in ssdp where devices[ip] != nil {
                group.addTask {
                    guard let location = response.location else { return (ip, UPnPInfo(server: response.server)) }
                    return (ip, await SSDP.describe(location, server: response.server))
                }
            }
            return await group.reduce(into: [IPv4: UPnPInfo]()) { $0[$1.0] = $1.1 }
        }
        for (ip, info) in upnp { devices[ip]?.upnp = info }

        let neighbours = options.ipv6 ? Dictionary(grouping: RoutingTable.ndpEntries(), by: \.mac) : [:]
        for ip in devices.keys {
            guard var device = devices[ip] else { continue }
            if device.mac == nil, let mac = device.advertisedMAC {
                device.mac = mac
                device.id = Device.identifier(ip: ip, mac: mac)
                device.vendor = vendors.vendor(for: mac)
            }
            if let mac = device.mac, let entries = neighbours[mac] {
                // Global addresses first; link-local ones (fe80::) are least useful.
                device.ipv6 = Array(Set(entries.map(\.address)))
                    .sorted { ($0.hasPrefix("fe80") ? 1 : 0, $0) < ($1.hasPrefix("fe80") ? 1 : 0, $1) }
            }
            device.kind = DeviceClassifier.classify(device)
            devices[ip] = device
        }
        let result = devices.values.sorted { $0.ip < $1.ip }
        onEvent(.snapshot(result))
        onEvent(.progress(.finished, 1))
        return result
    }

    /// Sends one ICMP echo to `host`; returns the round-trip time, or nil on timeout.
    public static func ping(_ host: IPv4, timeout: TimeInterval = 1.0) async throws -> TimeInterval? {
        try await ping([host], timeout: timeout)[host]
    }

    /// Sends one ICMP echo to each of `hosts` over a single socket.
    /// - Returns: Round-trip times for the hosts that replied within `timeout`.
    /// - Throws: ``SocketError`` when the ICMP socket cannot be created.
    public static func ping(_ hosts: [IPv4], timeout: TimeInterval = 1.0) async throws -> [IPv4: TimeInterval] {
        try await Blocking.run { token in
            Result { try ICMPPinger.sweep(hosts, timeout: timeout, token: token) }
        }.get()
    }

    /// Scans `ports` on one host; returns the open ones in ascending order.
    public static func scanPorts(_ ports: [UInt16], on host: IPv4, timeout: TimeInterval = 1.0,
                                 onProgress: @escaping @Sendable (Double) -> Void = { _ in }) async -> [UInt16] {
        let endpoints = ports.map { Endpoint(host: host, port: $0) }
        let total = Double(max(endpoints.count, 1))
        let results = await Blocking.run { token in
            TCPProber.probe(endpoints, timeout: timeout, token: token) { onProgress(Double($0) / total) }
        }
        return results.filter { $0.value == .open }.map(\.key.port).sorted()
    }
}
