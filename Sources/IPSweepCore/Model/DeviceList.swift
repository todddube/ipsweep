//
//  DeviceList.swift
//  IPSweepCore · IPSweep
//
//  Plain-text device lists and portable annotation files for import and export.
//

import Foundation

/// One line of a hand-written device list.
public struct DeviceListEntry: Hashable, Sendable {
    public var ip: IPv4
    public var mac: MACAddress?
    public var name: String?

    public init(ip: IPv4, mac: MACAddress? = nil, name: String? = nil) {
        self.ip = ip
        self.mac = mac
        self.name = name
    }
}

/// Reads lists such as `192.168.1.20  aa:bb:cc:dd:ee:ff  Garage camera`.
public enum DeviceList {
    /// Fields may be separated by commas, tabs or spaces; the MAC is optional and the rest
    /// of the line is the name. Blank lines, `#` comments and lines without an IP are skipped.
    public static func parse(_ text: String) -> [DeviceListEntry] {
        text.split(whereSeparator: \.isNewline).compactMap { line -> DeviceListEntry? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
            var fields = trimmed.split(whereSeparator: { $0 == "," || $0 == "\t" || $0 == " " })
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard let ip = fields.first.flatMap(IPv4.init) else { return nil }
            fields.removeFirst()
            var mac: MACAddress?
            if let first = fields.first, let parsed = MACAddress(first) {
                mac = parsed
                fields.removeFirst()
            }
            let name = fields.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            return DeviceListEntry(ip: ip, mac: mac, name: name.isEmpty ? nil : name)
        }
    }
}

/// The user's annotations for one device, in a form that survives a move between Macs.
public struct DeviceAnnotation: Hashable, Sendable, Codable {
    public var ip: IPv4
    public var mac: MACAddress?
    public var name: String?
    /// Absent from exports made before Type and Location were editable.
    public var kind: DeviceKind?
    public var location: String?
    public var notes: String?
    public var isTrusted: Bool
    public var isHidden: Bool
    public var isWatched: Bool

    private enum CodingKeys: String, CodingKey {
        case ip, mac, name, kind, location, notes, isTrusted, isHidden, isWatched
    }

    /// Decodes leniently: a type this build doesn't know (from a newer export) is dropped
    /// rather than failing the whole import.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ip = try c.decode(IPv4.self, forKey: .ip)
        mac = try c.decodeIfPresent(MACAddress.self, forKey: .mac)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        kind = try? c.decodeIfPresent(DeviceKind.self, forKey: .kind)
        location = try c.decodeIfPresent(String.self, forKey: .location)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        isTrusted = try c.decodeIfPresent(Bool.self, forKey: .isTrusted) ?? false
        isHidden = try c.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        isWatched = try c.decodeIfPresent(Bool.self, forKey: .isWatched) ?? false
    }

    public init(_ device: Device) {
        ip = device.ip
        mac = device.mac
        name = device.customName
        kind = device.customKind
        location = device.location
        notes = device.notes
        isTrusted = device.isTrusted
        isHidden = device.isHidden
        isWatched = device.isWatched
    }

    /// True when the device carries anything worth exporting.
    public var isMeaningful: Bool {
        name != nil || kind != nil || location != nil || notes != nil || isTrusted || isHidden || isWatched
    }

    /// A property list of every annotated device.
    public static func export(_ devices: [Device]) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        return try encoder.encode(devices.map(DeviceAnnotation.init).filter(\.isMeaningful))
    }

    public static func decode(_ data: Data) throws -> [DeviceAnnotation] {
        try PropertyListDecoder().decode([DeviceAnnotation].self, from: data)
    }

    /// Copies annotations onto matching records (by MAC, else by IP for MAC-less records).
    /// - Returns: How many records changed.
    @discardableResult
    public static func apply(_ annotations: [DeviceAnnotation], to records: inout [String: Device]) -> Int {
        var changed = 0
        for annotation in annotations {
            let match = records.values.first { device in
                if let mac = annotation.mac { return device.mac == mac }
                return device.mac == nil && device.ip == annotation.ip
            }
            guard var device = match else { continue }
            device.customName = annotation.name ?? device.customName
            if let kind = annotation.kind {
                device.customKind = kind
                device.kind = kind
            }
            device.location = annotation.location ?? device.location
            device.notes = annotation.notes ?? device.notes
            device.isTrusted = annotation.isTrusted
            device.isHidden = annotation.isHidden
            device.isWatched = annotation.isWatched
            records[device.id] = device
            changed += 1
        }
        return changed
    }
}
