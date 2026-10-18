//
//  VendorDatabase.swift
//  IPSweepCore · IPSweep
//
//  MAC-prefix to manufacturer lookup built from the public IEEE OUI registry.
//

import Foundation

/// Maps a MAC address's OUI to a short manufacturer name.
///
/// The table comes from the IEEE MA-L registry CSV, which is public and refreshed by
/// downloading it (``downloadURL``) instead of shipping a copy in the repository.
public struct VendorDatabase: Sendable {
    public static let downloadURL = URL(string: "https://standards-oui.ieee.org/oui/oui.csv")!

    private let table: [UInt32: String]

    public init(table: [UInt32: String] = [:]) {
        self.table = table
    }

    public var count: Int { table.count }

    /// Manufacturer for `mac`, or "Private address" for randomised (locally administered) MACs.
    public func vendor(for mac: MACAddress) -> String? {
        if let name = table[mac.oui] { return name }
        return mac.isLocallyAdministered ? "Private address" : nil
    }

    /// Loads a previously downloaded registry CSV.
    public init(contentsOf url: URL) throws {
        self.init(table: Self.parse(csv: try String(contentsOf: url, encoding: .utf8)))
    }

    /// Parses `Registry,Assignment,Organization Name,Organization Address` rows.
    public static func parse(csv: String) -> [UInt32: String] {
        var table: [UInt32: String] = [:]
        table.reserveCapacity(40_000)
        for line in csv.split(whereSeparator: \.isNewline) {
            let fields = splitCSV(line)
            guard fields.count >= 3, fields[0] == "MA-L", fields[1].count == 6,
                  let prefix = UInt32(fields[1], radix: 16) else { continue }
            table[prefix] = shortName(fields[2])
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
