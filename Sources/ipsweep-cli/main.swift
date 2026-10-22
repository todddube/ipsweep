//
//  main.swift
//  ipsweep-cli · IPSweep
//
//  Terminal front end for IPSweepCore: scan a subnet or port-scan one host.
//

import Foundation
import IPSweepCore

let usage = """
usage: ipsweep-cli [--interface en0] [--range 192.168.1.0/24,10.0.0.5-40] [--oui oui.csv] [--json]
                   [--community public] [--no-snmp]
       ipsweep-cli --ports <host> [--profile common|wellKnown|full] [--list 22,80,8000-8100]
"""

let arguments = Array(CommandLine.arguments.dropFirst())

func value(for flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

ResourceLimits.raiseFileDescriptorLimit()

if arguments.contains("--help") || arguments.contains("-h") {
    print(usage)
    exit(0)
}

if let target = value(for: "--ports") {
    guard let host = IPv4(target) else {
        FileHandle.standardError.write(Data("Invalid host \(target)\n".utf8))
        exit(2)
    }
    let ports = value(for: "--list").map(KnownPorts.parse)
        ?? PortProfile(rawValue: value(for: "--profile") ?? "common")?.ports ?? KnownPorts.common
    let open = await NetworkScanner.scanPorts(ports, on: host)
    for port in open {
        print("\(port)\t\(KnownPorts.name(for: port) ?? "")")
    }
    exit(0)
}

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(code)
}

let interfaces = NetworkInterface.current()
let interface: NetworkInterface
if let name = value(for: "--interface") {
    guard let match = interfaces.first(where: { $0.name == name }) else {
        fail("No active IPv4 interface named \(name). Available: \(interfaces.map(\.name).joined(separator: ", "))")
    }
    interface = match
} else {
    guard let first = interfaces.first else { fail("No active IPv4 interface found.", code: 1) }
    interface = first
}

var ranges = [IPv4Range(interface.subnet)]
if let text = value(for: "--range") {
    ranges = text.split(separator: ",").map { part in
        guard let parsed = IPv4Range(String(part)) else {
            fail("Invalid range \(part); use CIDR such as 192.168.1.0/24 or a range such as 192.168.1.20-80.")
        }
        return parsed
    }
}

var vendors = VendorDatabase()
if let path = value(for: "--oui") {
    do {
        vendors = try VendorDatabase(contentsOf: URL(fileURLWithPath: path))
    } catch {
        FileHandle.standardError.write(Data("Could not read \(path): \(error)\n".utf8))
    }
}

var options = ScanOptions(interface: interface, ranges: ranges)
options.snmp = !arguments.contains("--no-snmp")
options.snmpCommunity = value(for: "--community") ?? "public"
let quiet = arguments.contains("--json")
if !quiet {
    print("Scanning \(ranges.map(\.description).joined(separator: ", ")) on \(interface.displayName) (\(interface.name), \(interface.address))…")
}
let started = Date()
let devices: [Device]
do {
    devices = try await NetworkScanner(vendors: vendors).scan(options) { event in
        if !quiet, case .progress(let phase, let fraction) = event, fraction == 0 {
            FileHandle.standardError.write(Data("  \(phase.rawValue)…\n".utf8))
        }
    }
} catch {
    fail(error.localizedDescription, code: 1)
}

if quiet {
    FileHandle.standardOutput.write(try ScanExporter.json(devices))
    print()
} else {
    func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? String(text.prefix(width - 1)) + " " : text + String(repeating: " ", count: width - text.count)
    }
    print(pad("IP", 16) + pad("MAC", 19) + pad("VIA", 6) + pad("TYPE", 16) + pad("VENDOR", 20) + "NAME")
    for device in devices {
        print(pad(device.ip.description, 16) + pad(device.mac?.description ?? "-", 19)
              + pad(device.reachability.rawValue, 6) + pad(device.kind.label, 16)
              + pad(device.vendor ?? "-", 20) + device.displayName)
    }
    print(String(format: "%d devices in %.1fs", devices.count, Date().timeIntervalSince(started)))
}
