//
//  SSDP.swift
//  IPSweepCore · IPSweep
//
//  UPnP discovery: SSDP M-SEARCH plus device-description fetches for friendly names.
//

import Darwin
import Foundation

/// The parts of a UPnP device description that help identify a device.
public struct UPnPInfo: Hashable, Sendable, Codable {
    public var friendlyName: String?
    public var manufacturer: String?
    public var modelName: String?
    public var modelDescription: String?
    /// The SSDP `SERVER` header, e.g. `Linux/4.9 UPnP/1.0 Sonos/70.3`.
    public var server: String?
    public var deviceType: String?

    public init(friendlyName: String? = nil, manufacturer: String? = nil, modelName: String? = nil,
                modelDescription: String? = nil, server: String? = nil, deviceType: String? = nil) {
        self.friendlyName = friendlyName
        self.manufacturer = manufacturer
        self.modelName = modelName
        self.modelDescription = modelDescription
        self.server = server
        self.deviceType = deviceType
    }
}

/// Simple Service Discovery Protocol client.
public enum SSDP {
    /// Multicasts `ssdp:all` searches and groups the responders' headers by address.
    ///
    /// - Parameter interface: Local address of the interface to search on. Without it the
    ///   search leaves through the default route, which misses a non-primary LAN.
    public static func search(timeout: TimeInterval = 3, interface: IPv4? = nil,
                              token: CancellationToken = CancellationToken()) -> [IPv4: (server: String?, location: URL?)] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [:] }
        defer { close(fd) }
        fd.setNonBlocking()
        fd.setOption(IPPROTO_IP, IP_MULTICAST_TTL, 2)
        if var address = interface?.inAddr {
            setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &address, socklen_t(MemoryLayout<in_addr>.size))
        }

        let message = """
        M-SEARCH * HTTP/1.1\r
        HOST: 239.255.255.250:1900\r
        MAN: "ssdp:discover"\r
        MX: 2\r
        ST: ssdp:all\r
        \r

        """
        let group = IPv4(239, 255, 255, 250)
        // UDP is lossy and some devices only answer the second search.
        for _ in 0..<2 { _ = sendDatagram(fd, Array(message.utf8), to: group, port: 1900) }

        var results: [IPv4: (server: String?, location: URL?)] = [:]
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(timeout)
        while !token.isCancelled, Date() < deadline {
            guard waitReadable(fd, until: deadline, maxSlice: 0.2) else { continue }
            while let (bytes, from) = receiveDatagram(fd, into: &buffer) {
                let headers = parseHeaders(String(decoding: bytes, as: UTF8.self))
                var entry = results[from] ?? (nil, nil)
                entry.server = entry.server ?? headers["server"]
                // Prefer the root-device description; it names the whole box.
                if let location = headers["location"].flatMap(URL.init(string:)),
                   entry.location == nil || headers["st"] == "upnp:rootdevice" {
                    entry.location = location
                }
                results[from] = entry
            }
        }
        return results
    }

    /// Lowercased header map from an HTTP-over-UDP response.
    static func parseHeaders(_ text: String) -> [String: String] {
        var headers: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline).dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { headers[key] = value }
        }
        return headers
    }

    /// Fetches and parses a device description. Only LAN (private) hosts are contacted,
    /// so a spoofed `LOCATION` header can't make the scanner reach out to the internet.
    public static func describe(_ location: URL, server: String?) async -> UPnPInfo {
        var info = UPnPInfo(server: server)
        guard let host = location.host.flatMap(IPv4.init), host.isPrivate,
              location.scheme == "http" || location.scheme == "https" else { return info }
        var request = URLRequest(url: location, timeoutInterval: 3)
        request.setValue("IPSweep UPnP/1.0", forHTTPHeaderField: "User-Agent")
        // A failed fetch still leaves the SERVER header, which is useful on its own.
        guard let data = await fetchCapped(request, limit: 256 * 1024) else { return info }
        let xml = String(decoding: data, as: UTF8.self)
        info.friendlyName = firstElement("friendlyName", in: xml)
        info.manufacturer = firstElement("manufacturer", in: xml)
        info.modelName = firstElement("modelName", in: xml)
        info.modelDescription = firstElement("modelDescription", in: xml)
        info.deviceType = firstElement("deviceType", in: xml)
        return info
    }

    /// A session that never follows redirects (a LAN device could otherwise bounce the
    /// fetch to an internet host) and gives up on any description after 5 seconds overall.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 5
        return URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
    }()

    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }

    /// Streams the body and stops at `limit` bytes, so a hostile device can't exhaust memory.
    static func fetchCapped(_ request: URLRequest, limit: Int) async -> Data? {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count >= limit { break }
            }
            return data
        } catch {
            return nil
        }
    }

    /// Text of the first `<name>` element. The descriptions are small and flat enough
    /// that a full XML parser is unnecessary.
    static func firstElement(_ name: String, in xml: String) -> String? {
        guard let open = xml.range(of: "<\(name)>"),
              let close = xml.range(of: "</\(name)>", range: open.upperBound..<xml.endIndex) else { return nil }
        let value = xml[open.upperBound..<close.lowerBound]
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            // Last, so "&amp;lt;" decodes to the literal text "&lt;".
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

/// Wake-on-LAN magic packets.
public enum WakeOnLAN {
    /// Six 0xFF bytes followed by the MAC repeated sixteen times.
    public static func magicPacket(for mac: MACAddress) -> [UInt8] {
        [UInt8](repeating: 0xFF, count: 6) + Array([[UInt8]](repeating: mac.bytes, count: 16).joined())
    }

    /// Broadcasts the magic packet on UDP 9 to the global and (when known) subnet broadcast.
    /// - Returns: True if at least one send succeeded.
    @discardableResult
    public static func wake(_ mac: MACAddress, subnet: IPv4Subnet?) -> Bool {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        fd.setOption(SOL_SOCKET, SO_BROADCAST, 1)
        let packet = magicPacket(for: mac)
        var targets = [IPv4(255, 255, 255, 255)]
        if let subnet { targets.append(subnet.broadcast) }
        return targets.map { sendDatagram(fd, packet, to: $0, port: 9) > 0 }.contains(true)
    }
}
