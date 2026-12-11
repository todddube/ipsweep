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
import UniformTypeIdentifiers

/// Which devices the table shows.
enum DeviceFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case online = "Online"
    case offline = "Offline"
    case untrusted = "Unknown"
    case trusted = "Known"
    case watched = "Watched"

    var id: String { rawValue }
}

/// One user-defined address range in Settings ▸ Scanning, e.g. a remote office subnet.
struct ScanSegment: Codable, Hashable, Identifiable {
    var id = UUID()
    /// CIDR, `a.b.c.d-e.f.g.h`, `a.b.c.d-h` or a single address.
    var text: String
    var isEnabled = true

    var range: IPv4Range? { IPv4Range(text) }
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
    /// Whether scans cover the selected interface's own subnet.
    var includeLocalSubnet: Bool {
        didSet { UserDefaults.standard.set(includeLocalSubnet, forKey: Preferences.includeLocalSubnet) }
    }
    /// Extra ranges to sweep, each of which can be switched off.
    var segments: [ScanSegment] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(segments), forKey: Preferences.scanSegments) }
    }
    private(set) var gateway: IPv4?

    // MARK: Devices

    private(set) var records: [String: Device] = [:]
    var selection: Set<Device.ID> = []
    var searchText = ""
    var filter: DeviceFilter = .all
    /// The device whose Rename / Edit Details sheet is open.
    var editingDeviceID: Device.ID?

    // MARK: History

    /// Arrivals and departures, oldest first, pruned to the retention period.
    private(set) var events: [DeviceEvent] = []
    private var lastOnline: Set<Device.ID>?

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

    /// Heartbeat pings behind the main window's live animations; runs while the window is open.
    let live = LiveMonitor()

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
        let defaults = UserDefaults.standard
        selectedInterfaceID = defaults.string(forKey: Preferences.selectedInterface)
        includeLocalSubnet = defaults.bool(forKey: Preferences.includeLocalSubnet)
        segments = defaults.data(forKey: Preferences.scanSegments)
            .flatMap { try? JSONDecoder().decode([ScanSegment].self, from: $0) } ?? []
        // Earlier versions had one custom range that replaced the interface subnet.
        if let legacy = defaults.string(forKey: Preferences.customRange)?.trimmingCharacters(in: .whitespaces),
           !legacy.isEmpty {
            segments.append(ScanSegment(text: legacy))
            includeLocalSubnet = false
            defaults.removeObject(forKey: Preferences.customRange)
        }
        // A rename typed just before ⌘Q would otherwise be lost with its debounced save.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushPendingSave() }
        }
    }

    var selectedInterface: NetworkInterface? {
        interfaces.first { $0.id == selectedInterfaceID } ?? interfaces.first
    }

    /// The valid, enabled ranges the next scan covers, local subnet first.
    var targetRanges: [IPv4Range] {
        var ranges: [IPv4Range] = []
        if includeLocalSubnet, let subnet = selectedInterface?.subnet { ranges.append(IPv4Range(subnet)) }
        ranges += segments.filter(\.isEnabled).compactMap(\.range)
        return ranges
    }

    /// Enabled segments whose text doesn't parse.
    var invalidSegments: [ScanSegment] { segments.filter { $0.isEnabled && $0.range == nil } }

    /// A short label for the scan scope, e.g. "192.168.1.0/24 + 2 ranges".
    var scopeDescription: String {
        let ranges = targetRanges
        guard let first = ranges.first else { return "No ranges" }
        return ranges.count == 1 ? first.description : "\(first) + \(ranges.count - 1) more"
    }

    var allDevices: [Device] { Array(records.values) }

    /// Unknown devices that joined after the baseline scan, within the last day.
    func isNew(_ device: Device) -> Bool {
        guard let baselineDate, !device.isTrusted, !device.isThisMac else { return false }
        return device.firstSeen > baselineDate && Date().timeIntervalSince(device.firstSeen) < 86_400
    }
    var onlineCount: Int { records.values.filter { $0.isOnline && !$0.isHidden }.count }

    /// Records sharing a MAC with another record, which usually means a spoofed or
    /// cloned address, or one device bridging two IPs.
    var duplicateMACs: Set<MACAddress> {
        let online = records.values.filter(\.isOnline).compactMap(\.mac)
        return Set(Dictionary(grouping: online, by: { $0 }).filter { $0.value.count > 1 }.keys)
    }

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
            case .watched: guard device.isWatched else { return false }
            }
            guard !query.isEmpty else { return true }
            let haystack: [String?] = [device.displayName, device.ip.description, device.mac?.description,
                            device.vendor, device.hostname, device.kind.label, device.location, device.notes, device.model,
                            device.snmp?.description, device.ipv6.joined(separator: " ")]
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
        events = history.events
        lastOnline = history.lastOnline
        for var device in history.devices {
            device.reachability = .offline
            records[device.id] = device
        }
        updateDockBadge()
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
        // The menu bar or Settings can start a scan before the main window has loaded history.
        start()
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
        if let bad = invalidSegments.first {
            alertMessage = "“\(bad.text)” isn’t a valid range. Use CIDR such as 192.168.1.0/24, "
                + "or a range such as 192.168.1.20-192.168.1.80."
            return nil
        }
        let ranges = targetRanges
        let manual = records.values.filter { $0.isManual && !ranges.contains($0.ip) }.map(\.ip)
        guard !ranges.isEmpty || !manual.isEmpty else {
            alertMessage = "There is nothing to scan. Turn on the local subnet or a range in Settings ▸ Scanning."
            return nil
        }
        let defaults = UserDefaults.standard
        var options = ScanOptions(interface: interface, ranges: ranges)
        options.extraHosts = manual
        options.pingTimeout = max(0.2, defaults.double(forKey: Preferences.pingTimeout))
        options.pingRetries = max(0, defaults.integer(forKey: Preferences.pingRetries))
        options.tcpProbe = defaults.bool(forKey: Preferences.tcpProbe)
        options.resolveNames = defaults.bool(forKey: Preferences.resolveNames)
        options.bonjour = defaults.bool(forKey: Preferences.bonjour)
        options.netbios = defaults.bool(forKey: Preferences.netbios)
        options.upnp = defaults.bool(forKey: Preferences.upnp)
        options.snmp = defaults.bool(forKey: Preferences.snmp)
        options.snmpCommunity = defaults.string(forKey: Preferences.snmpCommunity) ?? "public"
        options.dhcpLeases = defaults.bool(forKey: Preferences.dhcpLeases)
        options.ipv6 = defaults.bool(forKey: Preferences.ipv6)
        return options
    }

    private func runScan(_ options: ScanOptions) async {
        let scope = options
        let scanner = NetworkScanner(vendors: vendors)
        let startedAt = Date()
        let hadBaseline = hasBaseline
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
                    merge(devices, scope: scope.covers, complete: false)
                }
            }
            do {
                let devices = try await work.value
                merge(devices, scope: scope.covers, complete: true)
                recordHistory(scope: scope.covers, since: startedAt, announceNew: hadBaseline)
                if baselineDate == nil { baselineDate = Date() }
                lastScanDate = Date()
                lastScanDuration = Date().timeIntervalSince(startedAt)
                saveReportIfEnabled()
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
        updateDockBadge()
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
    /// `scope` says which addresses the scan covered, so only those go offline.
    private func merge(_ observed: [Device], scope: (IPv4) -> Bool, complete: Bool) {
        var seenIDs = Set<String>()
        for var device in observed {
            // A scan that couldn't read MACs reports IP-keyed devices; fold them into the
            // MAC-keyed record already holding that IP instead of duplicating it.
            if device.mac == nil, records[device.id] == nil,
               let owner = records.values.filter({ $0.ip == device.ip && $0.mac != nil })
                   .max(by: { $0.lastSeen < $1.lastSeen }) {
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
                // Carry history over too, or the next scan logs a bogus arrival.
                if lastOnline?.remove(legacy.id) != nil { lastOnline?.insert(key) }
                for index in events.indices where events[index].deviceID == legacy.id { events[index].deviceID = key }
            }
            var incoming = device
            // The scan may have started before the vendor table finished loading.
            if incoming.vendor == nil, let mac = incoming.mac, let vendor = vendors.vendor(for: mac) {
                incoming.vendor = vendor
                incoming.kind = DeviceClassifier.classify(incoming)
            }
            if var existing = records[key] {
                existing.merge(observation: incoming)
                // Reclassify with the merged evidence, such as open ports from an earlier port scan.
                existing.kind = DeviceClassifier.classify(existing)
                records[key] = existing
            } else {
                records[key] = incoming
            }
            seenIDs.insert(key)
        }

        guard complete else { return }
        for (id, device) in records where !seenIDs.contains(id) && scope(device.ip) {
            records[id]?.reachability = .offline
            records[id]?.latency = nil
        }
    }

    // MARK: - History and alerts

    /// Logs arrivals and departures for the scan that began at `start`, and posts alerts.
    ///
    /// Newcomers are found by first-seen time rather than inside ``merge(_:scope:complete:)``
    /// because the scan's early snapshots create their records before the final merge runs.
    /// Departures only count for addresses this scan covered.
    private func recordHistory(scope: (IPv4) -> Bool, since start: Date, announceNew: Bool) {
        let now = Date()
        let online = Set(records.values.filter { $0.isOnline && scope($0.ip) }.map(\.id))
        let discovered = records.values.filter { $0.isOnline && $0.firstSeen >= start }
        let discoveredIDs = Set(discovered.map(\.id))
        var joined: [Device] = []
        var left: [Device] = []
        if let previous = lastOnline {
            joined = online.subtracting(previous).subtracting(discoveredIDs).compactMap { records[$0] }
            // IDs that no longer exist were re-keyed to a MAC, not departures.
            left = previous.compactMap { records[$0] }.filter { !$0.isOnline && scope($0.ip) }
        }
        let carried = (lastOnline ?? []).filter { id in records[id].map { !scope($0.ip) } ?? false }
        lastOnline = carried.union(online)

        func log(_ kind: DeviceEvent.Kind, _ devices: [Device]) {
            events += devices.sorted { $0.ip < $1.ip }.map {
                DeviceEvent(date: now, kind: kind, deviceID: $0.id, ip: $0.ip, name: $0.displayName)
            }
        }
        log(.discovered, discovered)
        log(.joined, joined)
        log(.left, left)
        pruneEvents()

        let defaults = UserDefaults.standard
        if announceNew, defaults.bool(forKey: Preferences.notifyNewDevices) {
            Notifier.announce(discovered.filter { !$0.isTrusted && !$0.isThisMac }.sorted { $0.ip < $1.ip })
        }
        let watchAlerts = defaults.bool(forKey: Preferences.notifyWatched)
        let departureAlerts = defaults.bool(forKey: Preferences.notifyDepartures)
        let arrivals = joined.filter { watchAlerts && $0.isWatched }
        let departures = left.filter { (watchAlerts && $0.isWatched) || (departureAlerts && !$0.isHidden) }
        Notifier.announce(arrivals: arrivals, departures: departures)
    }

    /// Drops events older than the retention setting, and keeps the log to a sane size.
    private func pruneEvents() {
        let days = max(1, UserDefaults.standard.integer(forKey: Preferences.historyDays))
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        events.removeAll { $0.date < cutoff }
        if events.count > 20_000 { events.removeFirst(events.count - 20_000) }
    }

    /// Events for one device, newest first.
    func events(for id: Device.ID) -> [DeviceEvent] {
        events.filter { $0.deviceID == id }.reversed()
    }

    func clearHistory() {
        start()
        events.removeAll()
        persist()
    }

    /// Shows the online count on the Dock icon, or clears it when the preference is off.
    func updateDockBadge() {
        let show = UserDefaults.standard.bool(forKey: Preferences.showDockBadge)
        NSApp?.dockTile.badgeLabel = show && onlineCount > 0 ? "\(onlineCount)" : nil
    }

    // MARK: - Device actions

    func update(_ id: Device.ID, _ change: (inout Device) -> Void) {
        guard var device = records[id] else { return }
        change(&device)
        records[id] = device
        updateDockBadge()
        schedulePersist()
    }

    /// Sets the user's type for a device, or with nil returns it to the detected type.
    func setKind(_ kind: DeviceKind?, for id: Device.ID) {
        update(id) { device in
            device.customKind = kind
            device.kind = DeviceClassifier.classify(device)
        }
    }

    /// Writes a save that ``schedulePersist()`` is still waiting on.
    func flushPendingSave() {
        if saveTask != nil { persist() }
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
        lastOnline?.subtract(ids)
        updateDockBadge()
        persist()
    }

    func trustAllOnline() {
        for (id, device) in records where device.isOnline { records[id]?.isTrusted = true }
        persist()
    }

    /// Empties the known list: every device goes back to Unknown.
    func clearKnownFlags() {
        for id in records.keys { records[id]?.isTrusted = false }
        persist()
    }

    func unhideAll() {
        for id in records.keys { records[id]?.isHidden = false }
        updateDockBadge()
        persist()
    }

    func clearCustomNames() {
        for id in records.keys { records[id]?.customName = nil }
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

    /// Adds devices by hand. Entries matching an existing record (by MAC, else by IP) just
    /// mark it manual and fill in a missing name.
    /// - Returns: How many entries were added or updated.
    @discardableResult
    func addManualDevices(_ entries: [DeviceListEntry]) -> Int {
        start()
        for entry in entries {
            let existing = records.values.first { record in
                if let mac = entry.mac { return record.mac == mac }
                return record.ip == entry.ip
            }
            if var device = existing {
                device.isManual = true
                if device.customName == nil { device.customName = entry.name }
                records[device.id] = device
            } else {
                var device = Device(ip: entry.ip, mac: entry.mac)
                device.isManual = true
                device.customName = entry.name
                device.vendor = entry.mac.flatMap(vendors.vendor(for:))
                device.kind = DeviceClassifier.classify(device)
                records[device.id] = device
            }
        }
        persist()
        return entries.count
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
            merge(updated, scope: { _ in false }, complete: false)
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
            // A cache missing any refinement registry (older versions, or a failed optional
            // download) is refreshed now rather than when MA-L turns 90 days old.
            let hasRefinements = VendorStore.fileURLs.dropFirst().allSatisfy {
                FileManager.default.fileExists(atPath: $0.path)
            }
            // Retried at most daily, so an unreachable registry doesn't cost a download per launch.
            let lastTry = UserDefaults.standard.object(forKey: Preferences.vendorRefreshAttempt) as? Date
            let triedRecently = lastTry.map { (0..<86_400).contains(Date().timeIntervalSince($0)) } ?? false
            if hasRefinements || triedRecently, let updated = VendorStore.lastUpdated,
               Date().timeIntervalSince(updated) < VendorStore.maxAge { return }
            UserDefaults.standard.set(Date(), forKey: Preferences.vendorRefreshAttempt)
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

    // MARK: - Persistence, import and export

    /// Writes history to disk. Does nothing until ``start()`` has loaded it, so an early scan
    /// can't replace the saved devices and their names with just what it found.
    private func persist() {
        guard started else { return }
        saveTask?.cancel()
        saveTask = nil
        store.save(DeviceHistory(devices: Array(records.values), baselineDate: baselineDate,
                                 events: events, lastOnline: lastOnline))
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

    /// Writes the scan to the report folder after a complete scan, when enabled in Settings.
    private func saveReportIfEnabled() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: Preferences.saveReports),
              let folder = defaults.string(forKey: Preferences.reportFolder), !folder.isEmpty else { return }
        let format = ExportFormat(rawValue: defaults.string(forKey: Preferences.reportFormat) ?? "") ?? .html
        let stamp = defaults.bool(forKey: Preferences.reportOverwrite)
            ? "" : " " + Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
                .replacingOccurrences(of: ":", with: "-")
        let url = URL(fileURLWithPath: folder, isDirectory: true)
            .appendingPathComponent("IPSweep report\(stamp).\(format.fileExtension)")
        do {
            let devices = records.values.filter { !$0.isHidden }.sorted { $0.ip < $1.ip }
            try ScanExporter.export(devices, as: format).write(to: url, options: .atomic)
        } catch {
            alertMessage = "Couldn’t save the scan report: \(error.localizedDescription)"
        }
    }

    /// Lets the user pick a file, returning its contents, or nil when cancelled.
    private func chooseFile(_ types: [UTType], prompt: String) -> Data? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.prompt = prompt
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            return try Data(contentsOf: url)
        } catch {
            alertMessage = "Couldn’t read \(url.lastPathComponent): \(error.localizedDescription)"
            return nil
        }
    }

    /// Imports a text list of devices (`IP [MAC] [name]` per line) as manual devices.
    func importDeviceList() {
        start()
        guard let data = chooseFile([.plainText], prompt: "Import") else { return }
        let entries = DeviceList.parse(String(decoding: data, as: UTF8.self))
        guard !entries.isEmpty else {
            alertMessage = "No devices found. Each line should start with an IP address, "
                + "optionally followed by a MAC address and a name."
            return
        }
        alertMessage = "Added \(addManualDevices(entries)) devices."
    }

    /// Imports a JSON scan saved by File ▸ Export. New devices join history as offline
    /// records; existing ones only gain annotations they lack.
    func importScan() {
        start()
        guard let data = chooseFile([.json], prompt: "Import") else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let devices = try decoder.decode([Device].self, from: data)
            var added = 0
            for var device in devices {
                if var existing = records[device.id] {
                    existing.customName = existing.customName ?? device.customName
                    existing.notes = existing.notes ?? device.notes
                    existing.location = existing.location ?? device.location
                    if existing.customKind == nil, let kind = device.customKind {
                        existing.customKind = kind
                        existing.kind = kind
                    }
                    existing.firstSeen = min(existing.firstSeen, device.firstSeen)
                    records[device.id] = existing
                } else {
                    device.reachability = .offline
                    device.latency = nil
                    if let mac = device.mac { device.vendor = vendors.vendor(for: mac) ?? device.vendor }
                    records[device.id] = device
                    added += 1
                }
            }
            persist()
            alertMessage = "Imported \(devices.count) devices (\(added) new)."
        } catch {
            alertMessage = "That file isn’t an IPSweep JSON export: \(error.localizedDescription)"
        }
    }

    /// Saves custom names, notes and flags as a property list for another Mac.
    func exportAnnotations() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "IPSweep names.plist"
        panel.allowedContentTypes = [.propertyList]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DeviceAnnotation.export(records.values.sorted { $0.ip < $1.ip }).write(to: url, options: .atomic)
        } catch {
            alertMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    /// Applies a names export from ``exportAnnotations()`` to matching records, by MAC or else by IP.
    func importAnnotations() {
        start()
        guard let data = chooseFile([.propertyList], prompt: "Import") else { return }
        do {
            let changed = DeviceAnnotation.apply(try DeviceAnnotation.decode(data), to: &records)
            persist()
            alertMessage = "Updated \(changed) devices."
        } catch {
            alertMessage = "That file isn’t an IPSweep names export: \(error.localizedDescription)"
        }
    }
}
