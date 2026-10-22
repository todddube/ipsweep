//
//  ScanExporter.swift
//  IPSweepCore · IPSweep
//
//  Serialises device lists to CSV, HTML and JSON for export.
//

import Foundation

/// Export formats offered by File ▸ Export.
public enum ExportFormat: String, CaseIterable, Sendable, Identifiable {
    case csv, tsv, html, json, text

    public var id: String { rawValue }
    public var fileExtension: String { self == .text ? "txt" : rawValue }

    public var label: String {
        switch self {
        case .csv: "Comma-Separated Values (.csv)"
        case .tsv: "Tab-Separated Values (.tsv)"
        case .text: "Simple List (.txt)"
        case .html: "Web Page (.html)"
        case .json: "JSON (.json)"
        }
    }
}

/// Renders device lists for File ▸ Export and the CLI's `--json` output.
public enum ScanExporter {
    static let columns = ["Name", "IP Address", "MAC Address", "Manufacturer", "Type",
                          "Hostname", "IPv6", "Status", "Open Ports", "Last Seen", "Notes"]

    /// Encodes `devices` in `format`; only JSON encoding can throw.
    public static func export(_ devices: [Device], as format: ExportFormat) throws -> Data {
        switch format {
        case .csv: Data(csv(devices).utf8)
        case .tsv: Data(tsv(devices).utf8)
        case .text: Data(list(devices).utf8)
        case .html: Data(html(devices).utf8)
        case .json: try json(devices)
        }
    }

    static func row(_ device: Device) -> [String] {
        [device.displayName, device.ip.description, device.mac?.description ?? "",
         device.vendor ?? "", device.kind.label, device.hostname ?? "",
         device.ipv6.joined(separator: " "),
         device.isOnline ? "Online" : "Offline",
         device.openPorts.map(String.init).joined(separator: " "),
         ISO8601DateFormatter().string(from: device.lastSeen), device.notes ?? ""]
    }

    /// RFC 4180 CSV: fields with commas, quotes or newlines are quoted, quotes doubled.
    ///
    /// Names come from the network (Bonjour, UPnP, NetBIOS), so a field that a spreadsheet
    /// would read as a formula (leading `=`, `+`, `-`, `@`, tab or CR) is prefixed with `'`
    /// to keep it text.
    public static func csv(_ devices: [Device]) -> String {
        func escape(_ raw: String) -> String {
            let field = raw.unicodeScalars.first.map { "=+-@\t\r".unicodeScalars.contains($0) } == true ? "'" + raw : raw
            guard field.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return field }
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let lines = [columns] + devices.map(row)
        return lines.map { $0.map(escape).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// Tab-separated values; tabs and line breaks inside fields become spaces.
    public static func tsv(_ devices: [Device]) -> String {
        func clean(_ field: String) -> String {
            String(field.map { $0 == "\t" || $0.isNewline ? " " : $0 })
        }
        let lines = [columns] + devices.map(row)
        return lines.map { $0.map(clean).joined(separator: "\t") }.joined(separator: "\n") + "\n"
    }

    /// One `IP [MAC] [custom name]` line per device, the format ``DeviceList/parse(_:)`` reads
    /// back. Only custom names are written, so a re-import can't pin a fallback label.
    public static func list(_ devices: [Device]) -> String {
        devices.map { device in
            [device.ip.description, device.mac?.description, device.customName]
                .compactMap { $0 }.joined(separator: "\t")
        }.joined(separator: "\n") + "\n"
    }

    /// A self-contained HTML table that follows the reader's light or dark appearance.
    public static func html(_ devices: [Device]) -> String {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        let header = columns.map { "<th>\(escape($0))</th>" }.joined()
        let body = devices.map { device in
            "<tr>" + row(device).map { "<td>\(escape($0))</td>" }.joined() + "</tr>"
        }.joined(separator: "\n")
        let date = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short)
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><title>IPSweep scan</title>
        <style>
        body{font:14px -apple-system,system-ui,sans-serif;margin:24px;color:#1d1d1f}
        table{border-collapse:collapse;width:100%}th,td{padding:6px 10px;text-align:left;border-bottom:1px solid #ddd}
        th{background:#f5f5f7}tr:nth-child(even) td{background:#fafafa}
        @media (prefers-color-scheme:dark){body{background:#1d1d1f;color:#f5f5f7}th{background:#2c2c2e}
        tr:nth-child(even) td{background:#242426}th,td{border-color:#3a3a3c}}
        </style></head><body>
        <h1>IPSweep scan</h1><p>\(devices.count) devices · \(escape(date))</p>
        <table><thead><tr>\(header)</tr></thead><tbody>
        \(body)
        </tbody></table></body></html>
        """
    }

    /// Pretty-printed JSON with ISO 8601 dates, decodable back into ``Device``.
    public static func json(_ devices: [Device]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(devices)
    }
}
