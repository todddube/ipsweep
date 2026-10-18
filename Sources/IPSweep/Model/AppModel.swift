//
//  AppModel.swift
//  IPSweep · IPSweep
//
//  Main-actor app state: interfaces, device history, scan lifecycle and user actions.
//

import AppKit
import Foundation
import IPSweepCore
import Observation

/// Which devices the table shows.
enum DeviceFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case online = "Online"
    case offline = "Offline"
    case untrusted = "Unknown"
    case trusted = "Known"

    var id: String { rawValue }
}

/// The app's single source of truth, shared by the main window, menu bar extra and Settings.
///
/// Scans run in a detached task; their events are funnelled back here so every state
/// change happens on the main actor.
@MainActor
@Observable
final class AppModel {
    // MARK: Network

    private(set) var interfaces: [NetworkInterface] = []
    var selectedInterfaceID: String? {
        didSet { UserDefaults.standard.set(selectedInterfaceID, forKey: Preferences.selectedInterface) }
    }
    /// Optional CIDR override, e.g. `10.0.0.0/24`; empty means the interface's subnet.
    var customRange: String {
        didSet { UserDefaults.standard.set(customRange, forKey: Preferences.customRange) }
    }
    private(set) var gateway: IPv4?

    // MARK: Devices

    private(set) var records: [String: Device] = [:]
    var selection: Set<Device.ID> = []
    var searchText = ""
    var filter: DeviceFilter = .all

    // MARK: Scan state

    private(set) var isScanning = false
    private(set) var phase: ScanPhase?
    private(set) var progress: Double = 0
    private(set) var lastScanDate: Date?
    private(set) var lastScanDuration: TimeInterval?
    var alertMessage: String?

    // MARK: Vendor data

    private(set) var vendors = VendorDatabase()
    private(set) var vendorStatus = "Loading manufacturer database…"
    private(set) var isUpdatingVendors = false

    private let store = DeviceStore()
    /// When the first complete scan finished; devices first seen later count as new.
    private(set) var baselineDate: Date?
    private var hasBaseline: Bool { baselineDate != nil }
    private var scanTask: Task<Void, Never>?
    private var loopTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var started = false

    init() {
        Preferences.registerDefaults()
        selectedInterfaceID = UserDefaults.standard.string(forKey: Preferences.selectedInterface)
        customRange = UserDefaults.standard.string(forKey: Preferences.customRange) ?? ""
    }

    var selectedInterface: NetworkInterface? {
        interfaces.first { $0.id == selectedInterfaceID } ?? interfaces.first
    }

    /// The subnet the next scan covers.
    var targetSubnet: IPv4Subnet? {
        let trimmed = customRange.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return IPv4Subnet(cidr: trimmed) }
        return selectedInterface?.subnet
    }

    var allDevices: [Device] { Array(records.values) }

    /// Unknown devices that joined after the baseline scan, within the last day.
    func isNew(_ device: Device) -> Bool {
        guard let baselineDate, !device.isTrusted, !device.isThisMac else { return false }
        return device.firstSeen > baselineDate && Date().timeIntervalSince(device.firstSeen) < 86_400
    }
    var onlineCount: Int { records.values.filter { $0.isOnline && !$0.isHidden }.count }

    /// Devices after search, filter and hidden-device rules, in ascending IP order.
    func visibleDevices(showHidden: Bool) -> [Device] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return records.values.filter { device in
            guard showHidden || !device.isHidden else { return false }
            switch filter {
            case .all: break
            case .online: guard device.isOnline else { return false }
            case .offline: guard !device.isOnline else { return false }
            case .untrusted: guard !device.isTrusted else { return false }
            case .trusted: guard device.isTrusted else { return false }
            }
            guard !query.isEmpty else { return true }
            let haystack = [device.displayName, device.ip.description, device.mac?.description,
                            device.vendor, device.hostname, device.kind.label, device.notes, device.model]
            return haystack.contains { $0?.lowercased().contains(query) == true }
        }
        .sorted { $0.ip < $1.ip }
    }

    // MARK: - Lifecycle

    /// Loads history and vendor data, then kicks off the first scan. Safe to call repeatedly.
    func start() {
        guard !started else { return }
        started = true
        let history = store.load()
        baselineDate = history.baselineDate
        for var device in history.devices {
            device.reachability = .offline
            records[device.id] = device
        }
        Task {
            await refreshInterfaces()
            if UserDefaults.standard.bool(forKey: Preferences.scanOnLaunch) { scan() }
        }
        Task { await loadVendors() }
        updateContinuousScanning()
    }

    /// Re-reads interfaces and the gateway on a background thread; enumeration can spawn
    /// `ifconfig`, which must not block (or re-enter) the main run loop.
    func refreshInterfaces() async {
        let (found, routes) = await Task.detached(priority: .userInitiated) {
            (NetworkInterface.current(), RoutingTable.defaultGateways())
        }.value
        interfaces = found
        if let selected = selectedInterfaceID, !interfaces.contains(where: { $0.id == selected }) {
            selectedInterfaceID = nil
        }
        let index = selectedInterface?.index
        gateway = routes.first { UInt32($0.interfaceIndex) == index }?.ip ?? routes.first?.ip
    }

    // MARK: - Scanning

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        phase = .sweeping
        progress = 0
        scanTask = Task {
            await refreshInterfaces()
            guard let options = scanOptions() else {
                isScanning = false
                phase = nil
                return
            }
            await runScan(options)
        }
    }

    /// Builds options from preferences, or sets `alertMessage` and returns nil.
    private func scanOptions() -> ScanOptions? {
        guard let interface = selectedInterface else {
            alertMessage = "No active network connection. Connect to Wi-Fi or Ethernet and try again."
            return nil
        }
        guard let subnet = targetSubnet else {
            alertMessage = "“\(customRange)” isn’t a valid range. Use CIDR notation such as 192.168.1.0/24."
            return nil
        }
        let defaults = UserDefaults.standard
        var options = ScanOptions(interface: interface, subnet: subnet)
        options.pingTimeout = max(0.2, defaults.double(forKey: Preferences.pingTimeout))
        options.pingRetries = max(0, defaults.integer(forKey: Preferences.pingRetries))
        options.tcpProbe = defaults.bool(forKey: Preferences.tcpProbe)
        options.resolveNames = defaults.bool(forKey: Preferences.resolveNames)
        options.bonjour = defaults.bool(forKey: Preferences.bonjour)
        options.netbios = defaults.bool(forKey: Preferences.netbios)
        options.upnp = defaults.bool(forKey: Preferences.upnp)
        return options
    }

    private func runScan(_ options: ScanOptions) async {
        let subnet = options.subnet
        let scanner = NetworkScanner(vendors: vendors)
        let startedAt = Date()
        let (events, continuation) = AsyncStream.makeStream(of: ScanEvent.self)
        let work = Task.detached {
            defer { continuation.finish() }
            return try await scanner.scan(options) { continuation.yield($0) }
        }
        // Cancel the detached scan as soon as Stop cancels us; the event stream then
        // finishes once the scanner unwinds.
        await withTaskCancellationHandler {
            // Events are consumed here, in order, on the main actor.
            for await event in events {
                switch event {
                case .progress(let phase, let fraction):
                    self.phase = phase
                    self.progress = fraction
                case .snapshot(let devices):
                    merge(devices, subnet: subnet, complete: false)
                }
            }
            do {
                let devices = try await work.value
                merge(devices, subnet: subnet, complete: true)
                lastScanDate = Date()
                lastScanDuration = Date().timeIntervalSince(startedAt)
            } catch is CancellationError {
                // Stopped by the user; keep whatever the snapshots delivered.
            } catch {
                alertMessage = error.localizedDescription
            }
        } onCancel: {
            work.cancel()
        }
        isScanning = false
        phase = nil
        persist()
    }

    func stop() {
        scanTask?.cancel()
    }

    /// Starts or stops the background rescan loop to match preferences.
    func updateContinuousScanning() {
        loopTask?.cancel()
        loopTask = nil
        guard UserDefaults.standard.bool(forKey: Preferences.continuousScan) else { return }
        let minutes = max(1, UserDefaults.standard.integer(forKey: Preferences.scanIntervalMinutes))
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled else { return }
                self?.scan()
            }
        }
    }

    /// Folds scan results into history.
    ///
    /// A device first seen without a MAC is keyed by IP; once its MAC turns up the
    /// record is re-keyed so annotations follow the hardware rather than the address.
    private func merge(_ observed: [Device], subnet: IPv4Subnet, complete: Bool) {
        var seenIDs = Set<String>()
        var newcomers: [Device] = []
        for var device in observed {
            // A scan that couldn't read MACs reports IP-keyed devices; fold them into the
            // MAC-keyed record already holding that IP instead of duplicating it.
            if device.mac == nil, records[device.id] == nil,
               let owner = records.values.first(where: { $0.ip == device.ip && $0.mac != nil }) {
                device.id = owner.id
            }
            let key = device.id
            if records[key] == nil, device.mac != nil,
               let legacy = records["ip:\(device.ip)"], legacy.mac == nil {
                records.removeValue(forKey: legacy.id)
                var moved = legacy
                moved.id = key
                records[key] = moved
                if selection.remove(legacy.id) != nil { selection.insert(key) }
            }
            var incoming = device
            // The scan may have started before the vendor table finished loading.
            if incoming.vendor == nil, let mac = incoming.mac, let vendor = vendors.vendor(for: mac) {
                incoming.vendor = vendor
                incoming.kind = DeviceClassifier.classify(incoming)
            }
            if var existing = records[key] {
                existing.merge(observation: incoming)
                records[key] = existing
            } else {
                records[key] = incoming
                if hasBaseline { newcomers.append(incoming) }
            }
            seenIDs.insert(key)
        }

        guard complete else { return }
        for (id, device) in records where !seenIDs.contains(id) && subnet.contains(device.ip) {
            records[id]?.reachability = .offline
            records[id]?.latency = nil
        }
        if UserDefaults.standard.bool(forKey: Preferences.notifyNewDevices) {
            Notifier.announce(newcomers.filter { !$0.isTrusted && !$0.isThisMac })
        }
        if baselineDate == nil { baselineDate = Date() }
    }

    // MARK: - Device actions

    func update(_ id: Device.ID, _ change: (inout Device) -> Void) {
        guard var device = records[id] else { return }
        change(&device)
        records[id] = device
        schedulePersist()
    }

    /// Coalesces saves from per-keystroke edits (names, notes) into one write.
    private func schedulePersist() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            persist()
        }
    }

    func remove(_ ids: Set<Device.ID>) {
        ids.forEach { records.removeValue(forKey: $0) }
        selection.subtract(ids)
        persist()
    }

    func trustAllOnline() {
        for (id, device) in records where device.isOnline { records[id]?.isTrusted = true }
        persist()
    }

    func clearOffline() {
        let offline = Set(records.values.filter { !$0.isOnline }.map(\.id))
        remove(offline)
    }

    func wake(_ device: Device) {
        guard let mac = device.mac else { return }
        if !WakeOnLAN.wake(mac, subnet: selectedInterface?.subnet) {
            alertMessage = "Couldn’t send the Wake-on-LAN packet."
        }
    }

    func open(_ device: Device, scheme: String, port: UInt16? = nil) {
        var components = URLComponents()
        components.scheme = scheme
        components.host = device.ip.description
        if let port { components.port = Int(port) }
        if let url = components.url { NSWorkspace.shared.open(url) }
    }

    /// Asks for an administrator password, reads the ARP table as root and fills in MACs.
    func readMACsWithPrivileges() {
        do {
            let entries = try PrivilegedARP.read()
            let byIP = Dictionary(entries.map { ($0.ip, $0.mac) }, uniquingKeysWith: { first, _ in first })
            var updated: [Device] = []
            for device in records.values {
                guard let mac = byIP[device.ip], device.mac != mac else { continue }
                var copy = device
                copy.mac = mac
                copy.vendor = vendors.vendor(for: mac)
                copy.id = Device.identifier(ip: device.ip, mac: mac)
                copy.kind = DeviceClassifier.classify(copy)
                updated.append(copy)
            }
            if let subnet = targetSubnet { merge(updated, subnet: subnet, complete: false) }
            persist()
            if updated.isEmpty { alertMessage = "No additional MAC addresses were found." }
        } catch PrivilegedARP.Failure.cancelled {
            return
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    // MARK: - Vendor database

    private func loadVendors() async {
        if let cached = await VendorStore.loadCached() {
            setVendors(cached)
            if let updated = VendorStore.lastUpdated, Date().timeIntervalSince(updated) < VendorStore.maxAge { return }
        }
        await updateVendors()
    }

    func updateVendors() async {
        guard !isUpdatingVendors else { return }
        isUpdatingVendors = true
        defer { isUpdatingVendors = false }
        vendorStatus = "Downloading manufacturer database…"
        do {
            setVendors(try await VendorStore.download())
        } catch {
            vendorStatus = vendors.count > 0
                ? "\(vendors.count.formatted()) manufacturers (update failed)"
                : "Manufacturer database unavailable: \(error.localizedDescription)"
        }
    }

    private func setVendors(_ database: VendorDatabase) {
        vendors = database
        vendorStatus = "\(database.count.formatted()) manufacturers"
        for (id, device) in records {
            guard let mac = device.mac else { continue }
            records[id]?.vendor = database.vendor(for: mac)
            if let updated = records[id] { records[id]?.kind = DeviceClassifier.classify(updated) }
        }
    }

    // MARK: - Persistence and export

    private func persist() {
        store.save(DeviceHistory(devices: Array(records.values), baselineDate: baselineDate))
    }

    func export(_ devices: [Device], as format: ExportFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "IPSweep \(Date().formatted(.iso8601.year().month().day())).\(format.fileExtension)"
        panel.allowedContentTypes = [.init(filenameExtension: format.fileExtension) ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ScanExporter.export(devices, as: format).write(to: url, options: .atomic)
        } catch {
            alertMessage = "Export failed: \(error.localizedDescription)"
        }
    }
}
