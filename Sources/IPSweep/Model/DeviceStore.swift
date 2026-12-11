//
//  DeviceStore.swift
//  IPSweep · IPSweep
//
//  Persists device history and annotations as JSON in Application Support.
//

import Foundation
import IPSweepCore
import os

/// One arrival or departure in the network's history.
struct DeviceEvent: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Seen for the first time ever.
        case discovered
        /// Back online after being absent from the previous scan.
        case joined
        /// Present in the previous scan, absent from this one.
        case left
    }

    var id = UUID()
    var date: Date
    var kind: Kind
    var deviceID: Device.ID
    var ip: IPv4
    /// The device's name when the event happened, so the log reads well after renames.
    var name: String
}

/// What survives a relaunch: every device ever seen, the event log, and the last online set.
struct DeviceHistory: Codable {
    var devices: [Device] = []
    /// When the first full scan finished. New-device alerts stay quiet until then.
    var baselineDate: Date?
    var events: [DeviceEvent] = []
    /// Devices online at the end of the last complete scan; nil before the first one.
    var lastOnline: Set<Device.ID>?

    init(devices: [Device] = [], baselineDate: Date? = nil, events: [DeviceEvent] = [],
         lastOnline: Set<Device.ID>? = nil) {
        self.devices = devices
        self.baselineDate = baselineDate
        self.events = events
        self.lastOnline = lastOnline
    }

    private enum CodingKeys: String, CodingKey { case devices, baselineDate, events, lastOnline }

    /// Older files lack `events` and `lastOnline`; they load with those empty. A log this
    /// build can't read is dropped rather than failing the load, which would discard devices.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        devices = try c.decodeIfPresent([Device].self, forKey: .devices) ?? []
        baselineDate = try c.decodeIfPresent(Date.self, forKey: .baselineDate)
        events = (try? c.decodeIfPresent([DeviceEvent].self, forKey: .events)) ?? []
        lastOnline = (try? c.decodeIfPresent(Set<Device.ID>.self, forKey: .lastOnline)) ?? nil
    }
}

/// Reads and writes ``DeviceHistory`` atomically.
struct DeviceStore {
    private static let logger = Logger(subsystem: "com.todddube.IPSweep", category: "store")

    /// `~/Library/Application Support/IPSweep`, created on demand.
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("IPSweep", isDirectory: true)
        // Failure surfaces on the subsequent read or write, which logs it.
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private var fileURL: URL { Self.directory.appendingPathComponent("devices.json") }

    func load() -> DeviceHistory {
        guard let data = try? Data(contentsOf: fileURL) else { return DeviceHistory() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(DeviceHistory.self, from: data)
        } catch {
            // Keep the file for recovery; the next save would otherwise overwrite it.
            let backup = Self.directory.appendingPathComponent("devices.unreadable-\(Int(Date().timeIntervalSince1970)).json")
            let moved = (try? FileManager.default.moveItem(at: fileURL, to: backup)) != nil
            Self.logger.error("""
                Unreadable device history (\(error.localizedDescription, privacy: .public)); \
                \(moved ? "moved to \(backup.lastPathComponent)" : "could not move it aside", privacy: .public)
                """)
            return DeviceHistory()
        }
    }

    func save(_ history: DeviceHistory) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(history).write(to: fileURL, options: .atomic)
        } catch {
            Self.logger.error("Could not save device history: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Downloads and caches the IEEE OUI registry used for manufacturer names.
enum VendorStore {
    /// The MA-L registry; its age decides when to refresh.
    static var fileURL: URL { DeviceStore.directory.appendingPathComponent("oui.csv") }

    /// Every cached registry, MA-L first (it must exist; the rest are optional).
    static var fileURLs: [URL] {
        ["oui.csv", "mam.csv", "oui36.csv", "iab.csv"].map { DeviceStore.directory.appendingPathComponent($0) }
    }

    /// The registry changes slowly; refresh it when older than this.
    static let maxAge: TimeInterval = 60 * 60 * 24 * 90

    static var lastUpdated: Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    static func loadCached() async -> VendorDatabase? {
        let urls = fileURLs
        return await Task.detached(priority: .utility) {
            try? VendorDatabase(contentsOf: urls)
        }.value
    }

    /// Fetches the registries, validates MA-L, then replaces the cache. The smaller MA-M,
    /// MA-S and IAB files only refine MA-L, so a failure fetching one of them is ignored.
    static func download() async throws -> VendorDatabase {
        try await fetch(VendorDatabase.downloadURL, to: fileURL, minimumEntries: 1000)
        for url in fileURLs.dropFirst() {
            guard let source = VendorDatabase.downloadURLs[url.lastPathComponent] else { continue }
            _ = try? await fetch(source, to: url, minimumEntries: 100)
        }
        let urls = fileURLs
        return try await Task.detached(priority: .utility) { try VendorDatabase(contentsOf: urls) }.value
    }

    /// Downloads one registry CSV and swaps it into place if it parses to enough entries.
    private static func fetch(_ source: URL, to destination: URL, minimumEntries: Int) async throws {
        let (temp, response) = try await URLSession.shared.download(from: source)
        // Removes the download if validation fails; after a successful replace it's already gone.
        defer { try? FileManager.default.removeItem(at: temp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let count = try await Task.detached(priority: .utility) { try VendorDatabase(contentsOf: temp).count }.value
        guard count >= minimumEntries else { throw URLError(.cannotParseResponse) }
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
    }
}
