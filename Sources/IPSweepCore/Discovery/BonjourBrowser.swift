//
//  BonjourBrowser.swift
//  IPSweepCore · IPSweep
//
//  Discovers advertised mDNS services and maps them to IPv4 addresses via dns_sd.
//

import Foundation
import dnssd

/// One advertised Bonjour service instance resolved to a host.
public struct BonjourService: Hashable, Sendable, Codable {
    /// Instance name, often user-friendly ("Living Room", "Todd's MacBook Pro").
    public var name: String
    /// Service type without the domain, e.g. `_airplay._tcp`.
    public var type: String
    /// Target host name, e.g. `Todds-MBP.local`.
    public var host: String
    public var port: UInt16
    public var txt: [String: String]
}

/// Browses Bonjour for a bounded time window.
///
/// Uses the `dns_sd` C API on a private queue rather than `NetServiceBrowser` (deprecated,
/// run-loop bound) or `NWBrowser` (no address resolution). It enumerates every service
/// type on the network with the `_services._dns-sd._udp` meta-query, then browses,
/// resolves and looks up IPv4 addresses for each instance.
public final class BonjourBrowser: @unchecked Sendable {
    // @unchecked: all mutable state is confined to `queue`, which also runs every dns_sd callback.
    private let queue = DispatchQueue(label: "IPSweep.bonjour")
    private var refs: [DNSServiceRef] = []
    private var browsedTypes: Set<String> = []
    private var contexts: [Context] = []
    private var results: [IPv4: Set<BonjourService>] = [:]
    private var continuation: CheckedContinuation<[IPv4: Set<BonjourService>], Never>?

    /// Per-request state handed to C callbacks as an unretained pointer; kept alive by `contexts`.
    private final class Context {
        unowned let owner: BonjourBrowser
        var service: BonjourService?
        init(owner: BonjourBrowser, service: BonjourService? = nil) {
            self.owner = owner
            self.service = service
        }
    }

    /// Service types browsed even if the meta-query misses them.
    public static let defaultTypes = [
        "_airplay._tcp", "_raop._tcp", "_companion-link._tcp", "_device-info._tcp",
        "_homekit._tcp", "_hap._tcp", "_googlecast._tcp", "_spotify-connect._tcp",
        "_ipp._tcp", "_ipps._tcp", "_printer._tcp", "_pdl-datastream._tcp", "_scanner._tcp",
        "_smb._tcp", "_afpovertcp._tcp", "_ssh._tcp", "_sftp-ssh._tcp", "_rfb._tcp",
        "_http._tcp", "_https._tcp", "_workstation._tcp", "_sleep-proxy._udp",
        "_sonos._tcp", "_amzn-wplay._tcp", "_matter._tcp", "_matterc._udp",
        "_meshcop._udp", "_hue._tcp", "_androidtvremote2._tcp", "_mediaremotetv._tcp",
        "_adisk._tcp", "_touch-able._tcp", "_apple-mobdev2._tcp",
    ]

    public init() {}

    /// Browses for `duration` seconds and returns every service seen, grouped by address.
    ///
    /// Cancelling the calling task ends the browse early with whatever has been found.
    /// Calls on one instance should not overlap; sequential calls each start fresh.
    public func discover(duration: TimeInterval = 4,
                         types: [String] = BonjourBrowser.defaultTypes) async -> [IPv4: Set<BonjourService>] {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    self.browsedTypes = []
                    self.results = [:]
                    self.continuation = continuation
                    self.startMetaQuery()
                    types.forEach(self.browse)
                    self.queue.asyncAfter(deadline: .now() + duration) { self.finish() }
                }
            }
        } onCancel: {
            queue.async { self.finish() }
        }
    }

    /// Tears down every dns_sd request and resumes the caller once; later calls are no-ops.
    private func finish() {
        guard let continuation else { return }
        self.continuation = nil
        refs.forEach(DNSServiceRefDeallocate)
        refs.removeAll()
        contexts.removeAll()
        continuation.resume(returning: results)
    }

    // MARK: - dns_sd plumbing (all on `queue`)

    private func retain(_ context: Context) -> UnsafeMutableRawPointer {
        contexts.append(context)
        return Unmanaged.passUnretained(context).toOpaque()
    }

    private func attach(_ ref: DNSServiceRef?, _ error: DNSServiceErrorType) {
        guard error == kDNSServiceErr_NoError, let ref else { return }
        DNSServiceSetDispatchQueue(ref, queue)
        refs.append(ref)
    }

    private func startMetaQuery() {
        var ref: DNSServiceRef?
        let error = DNSServiceBrowse(&ref, 0, 0, "_services._dns-sd._udp", "local.", { _, flags, _, error, name, regtype, _, context in
            guard error == kDNSServiceErr_NoError, flags & kDNSServiceFlagsAdd != 0,
                  let name, let regtype, let context else { return }
            let owner = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue().owner
            // Meta-query answers arrive as name "_airplay", regtype "_tcp.local.".
            let proto = String(cString: regtype).split(separator: ".").first.map(String.init) ?? "_tcp"
            owner.browse("\(String(cString: name)).\(proto)")
        }, retain(Context(owner: self)))
        attach(ref, error)
    }

    private func browse(_ type: String) {
        guard browsedTypes.insert(type).inserted else { return }
        var ref: DNSServiceRef?
        let error = DNSServiceBrowse(&ref, 0, 0, type, "local.", { _, flags, interface, error, name, regtype, domain, context in
            guard error == kDNSServiceErr_NoError, flags & kDNSServiceFlagsAdd != 0,
                  let name, let regtype, let domain, let context else { return }
            let owner = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue().owner
            owner.resolve(name: String(cString: name), type: String(cString: regtype),
                          domain: String(cString: domain), interface: interface)
        }, retain(Context(owner: self)))
        attach(ref, error)
    }

    private func resolve(name: String, type: String, domain: String, interface: UInt32) {
        let cleanType = type.hasSuffix(".") ? String(type.dropLast()) : type
        let context = Context(owner: self, service: BonjourService(name: name, type: cleanType,
                                                                    host: "", port: 0, txt: [:]))
        var ref: DNSServiceRef?
        let error = DNSServiceResolve(&ref, 0, interface, name, type, domain, { _, _, interface, error, _, host, port, txtLength, txt, context in
            guard error == kDNSServiceErr_NoError, let host, let context else { return }
            let ctx = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue()
            guard var service = ctx.service else { return }
            service.host = String(cString: host).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            service.port = UInt16(bigEndian: port)
            service.txt = BonjourBrowser.parseTXT(txt, length: txtLength)
            ctx.owner.lookupAddress(for: service, host: String(cString: host), interface: interface)
        }, retain(context))
        attach(ref, error)
    }

    private func lookupAddress(for service: BonjourService, host: String, interface: UInt32) {
        var ref: DNSServiceRef?
        let error = DNSServiceGetAddrInfo(&ref, 0, interface, DNSServiceProtocol(kDNSServiceProtocol_IPv4), host, { _, flags, _, error, _, address, _, context in
            guard error == kDNSServiceErr_NoError, flags & kDNSServiceFlagsAdd != 0,
                  let address, Int32(address.pointee.sa_family) == AF_INET, let context else { return }
            let ctx = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue()
            guard let service = ctx.service else { return }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { IPv4(inAddr: $0.pointee.sin_addr) }
            ctx.owner.results[ip, default: []].insert(service)
        }, retain(Context(owner: self, service: service)))
        attach(ref, error)
    }

    /// Decodes a raw TXT record into key/value pairs; keys without a value map to "".
    static func parseTXT(_ txt: UnsafeRawPointer?, length: UInt16) -> [String: String] {
        guard let txt, length > 0 else { return [:] }
        var result: [String: String] = [:]
        let count = TXTRecordGetCount(length, txt)
        var key = [CChar](repeating: 0, count: 256)
        for index in 0..<count {
            var valueLength: UInt8 = 0
            var value: UnsafeRawPointer?
            guard TXTRecordGetItemAtIndex(length, txt, index, UInt16(key.count), &key,
                                          &valueLength, &value) == kDNSServiceErr_NoError else { continue }
            let text = value.map { String(decoding: UnsafeRawBufferPointer(start: $0, count: Int(valueLength)), as: UTF8.self) } ?? ""
            result[String(nulTerminated: key)] = text
        }
        return result
    }
}
