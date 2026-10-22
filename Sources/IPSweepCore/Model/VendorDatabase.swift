//
//  VendorDatabase.swift
//  IPSweepCore · IPSweep
//
//  MAC-prefix to manufacturer lookup built from the public IEEE OUI registry.
//

import Foundation

/// A registry block: the first `bits` bits of a MAC address (24 for MA-L, 28 for MA-M,
/// 36 for MA-S and IAB).
public struct VendorPrefix: Hashable, Sendable {
    public let bits: Int
    public let value: UInt64

    public init(bits: Int, value: UInt64) {
        self.bits = bits
        self.value = value
    }

    init(_ mac: MACAddress, bits: Int) {
        self.init(bits: bits, value: mac.bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) } >> UInt64(48 - bits))
    }
}

/// Maps a MAC address's registry block to a short manufacturer name.
///
/// The tables come from the IEEE registry CSVs, which are public and refreshed by
/// downloading them (``downloadURLs``) instead of shipping a copy in the repository.
/// Lookups try the most specific block first, because the MA-L entries that IEEE splits
/// into MA-M and MA-S blocks just name "IEEE Registration Authority".
public struct VendorDatabase: Sendable {
    /// Registry CSVs keyed by cache file name. Only `oui.csv` (MA-L) is required; the
    /// MA-M, MA-S and IAB files refine it. A dictionary has no order, so callers that need
    /// MA-L first, such as the multi-file initializer, must order the URLs themselves.
    public static let downloadURLs: [String: URL] = [
        "oui.csv": URL(string: "https://standards-oui.ieee.org/oui/oui.csv")!,
        "mam.csv": URL(string: "https://standards-oui.ieee.org/oui28/mam.csv")!,
        "oui36.csv": URL(string: "https://standards-oui.ieee.org/oui36/oui36.csv")!,
        "iab.csv": URL(string: "https://standards-oui.ieee.org/iab/iab.csv")!,
    ]
    public static let downloadURL = downloadURLs["oui.csv"]!

    private static let lengths = [36, 28, 24]

    private let table: [VendorPrefix: String]

    public init(table: [VendorPrefix: String] = [:]) {
        self.table = table
    }

    public var count: Int { table.count }

    /// Manufacturer for `mac`, or "Private address" for randomised (locally administered) MACs.
    public func vendor(for mac: MACAddress) -> String? {
        for bits in Self.lengths {
            if let name = table[VendorPrefix(mac, bits: bits)] { return name }
        }
        return mac.isLocallyAdministered ? "Private address" : nil
    }

    /// Loads one previously downloaded registry CSV.
    public init(contentsOf url: URL) throws {
        try self.init(contentsOf: [url])
    }

    /// Loads and merges several registry CSVs; missing files are skipped, but the first must exist.
    public init(contentsOf urls: [URL]) throws {
        var merged: [VendorPrefix: String] = [:]
        for (index, url) in urls.enumerated() {
            guard index == 0 || FileManager.default.fileExists(atPath: url.path) else { continue }
            merged.merge(Self.parse(csv: try String(contentsOf: url, encoding: .utf8))) { $1 }
        }
        self.init(table: merged)
    }

    /// Parses `Registry,Assignment,Organization Name,Organization Address` rows from the
    /// MA-L, MA-M, MA-S and IAB registries.
    public static func parse(csv: String) -> [VendorPrefix: String] {
        var table: [VendorPrefix: String] = [:]
        table.reserveCapacity(40_000)
        for line in csv.split(whereSeparator: \.isNewline) {
            let fields = splitCSV(line)
            guard fields.count >= 3 else { continue }
            let digits = switch fields[0] {
            case "MA-L": 6
            case "MA-M": 7
            case "MA-S", "IAB": 9
            default: 0
            }
            guard digits > 0, fields[1].count == digits, let value = UInt64(fields[1], radix: 16) else { continue }
            table[VendorPrefix(bits: digits * 4, value: value)] = shortName(fields[2])
        }
        return table
    }

    /// Splits one CSV row, honouring quoted fields with embedded commas and `""` escapes.
    static func splitCSV(_ line: Substring) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false
        var iterator = line.makeIterator()
        while let char = iterator.next() {
            switch char {
            case "\"" where inQuotes:
                // Peek: a doubled quote is a literal quote, otherwise the field closes.
                if let next = iterator.next() {
                    if next == "\"" { current.append("\"") } else {
                        inQuotes = false
                        if next == "," { fields.append(current); current = "" } else { current.append(next) }
                    }
                } else {
                    inQuotes = false
                }
            case "\"":
                inQuotes = true
            case "," where !inQuotes:
                fields.append(current)
                current = ""
            default:
                current.append(char)
            }
        }
        fields.append(current)
        return fields
    }

    private static let suffixes = [
        ", inc.", ", inc", " inc.", " inc", ", ltd.", " ltd.", " ltd", ", llc", " llc",
        " co.,ltd.", " co., ltd.", " co.,ltd", " co., ltd", " co.", " corporation", " corp.",
        " corp", " gmbh", " ag", " s.a.", " b.v.", " limited", " technologies", " technology",
        " electronics", " international", " (shanghai)", " (shenzhen)",
    ]

    /// Trims legal suffixes and SHOUTING so table cells stay readable
    /// ("SAMSUNG ELECTRONICS CO.,LTD" becomes "Samsung").
    static func shortName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            for suffix in suffixes where name.lowercased().hasSuffix(suffix) && name.count > suffix.count + 1 {
                name = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
                changed = true
            }
        }
        let letters = name.filter(\.isLetter)
        if !letters.isEmpty, letters.allSatisfy(\.isUppercase), name.count > 4 {
            name = name.capitalized
        }
        return name
    }
}
