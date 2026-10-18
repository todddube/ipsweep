//
//  DeviceStore.swift
//  IPSweep · IPSweep
//
//  Persists device history and annotations as JSON in Application Support.
//

import Foundation
import IPSweepCore
import os

/// What survives a relaunch: every device ever seen, plus whether a first scan has finished.
struct DeviceHistory: Codable {
    var devices: [Device] = []
    /// When the first full scan finished. New-device alerts stay quiet until then.
    var baselineDate: Date?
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
            Self.logger.error("Discarding unreadable device history: \(error.localizedDescription, privacy: .public)")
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
    static var fileURL: URL { DeviceStore.directory.appendingPathComponent("oui.csv") }

    /// The registry changes slowly; refresh it when older than this.
    static let maxAge: TimeInterval = 60 * 60 * 24 * 90

    static var lastUpdated: Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    static func loadCached() async -> VendorDatabase? {
        let url = fileURL
        return await Task.detached(priority: .utility) {
            try? VendorDatabase(contentsOf: url)
        }.value
    }

    /// Fetches a fresh registry, validates that it parses, then replaces the cache.
    static func download() async throws -> VendorDatabase {
        let (temp, response) = try await URLSession.shared.download(from: VendorDatabase.downloadURL)
        // Removes the download if validation fails; after a successful replace it's already gone.
        defer { try? FileManager.default.removeItem(at: temp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let database = try await Task.detached(priority: .utility) { try VendorDatabase(contentsOf: temp) }.value
        guard database.count > 1000 else { throw URLError(.cannotParseResponse) }
        _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temp)
        return database
    }
}
