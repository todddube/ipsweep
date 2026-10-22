//
//  ModelTests.swift
//  IPSweepCoreTests · IPSweep
//
//  Tests for vendor parsing, classification, naming, merging and export.
//

import Foundation
import Testing
@testable import IPSweepCore

@Suite("Device model")
struct ModelTests {
    @Test func vendorCSVParsing() throws {
        let csv = """
        Registry,Assignment,Organization Name,Organization Address
        MA-L,A483E7,"Apple, Inc.",1 Infinite Loop Cupertino CA US 95014
        MA-L,002454,"SAMSUNG ELECTRONICS CO.,LTD","416, Maetan-3dong"
        MA-M,70B3D5123,Tiny Corp,Somewhere
        MA-L,B827EB,Raspberry Pi Foundation,Cambridge GB
        """
        let db = VendorDatabase(table: VendorDatabase.parse(csv: csv))
        #expect(db.count == 3)
        #expect(db.vendor(for: try #require(MACAddress("a4:83:e7:00:00:01"))) == "Apple")
        #expect(db.vendor(for: try #require(MACAddress("00:24:54:00:00:01"))) == "Samsung")
        #expect(db.vendor(for: try #require(MACAddress("e2:00:00:00:00:01"))) == "Private address")
        #expect(db.vendor(for: try #require(MACAddress("00:00:01:00:00:01"))) == nil)
    }

    @Test func csvSplitHandlesQuotes() {
        #expect(VendorDatabase.splitCSV(#"a,"b, c","say ""hi""",d"#) == ["a", "b, c", #"say "hi""#, "d"])
    }

    @Test func classifierUsesStrongestEvidence() {
        var device = Device(ip: IPv4(192, 168, 1, 10), mac: nil)
        device.services = [BonjourService(name: "Den", type: "_device-info._tcp", host: "den.local",
                                          port: 0, txt: ["model": "iPhone15,2"])]
        device.vendor = "Hon Hai"
        #expect(DeviceClassifier.classify(device) == .phone)

        var printer = Device(ip: IPv4(192, 168, 1, 11), mac: nil)
        printer.services = [BonjourService(name: "HP", type: "_ipp._tcp", host: "hp.local", port: 631, txt: [:])]
        #expect(DeviceClassifier.classify(printer) == .printer)

        var gateway = Device(ip: IPv4(192, 168, 1, 1), mac: nil)
        gateway.isGateway = true
        #expect(DeviceClassifier.classify(gateway) == .router)

        var pi = Device(ip: IPv4(192, 168, 1, 12), mac: nil)
        pi.vendor = "Raspberry Pi Foundation"
        #expect(DeviceClassifier.classify(pi) == .linux)
    }

    @Test func displayNamePrecedence() {
        var device = Device(ip: IPv4(10, 0, 0, 5), mac: nil)
        #expect(device.displayName == "10.0.0.5")
        device.vendor = "Sonos"
        #expect(device.displayName == "Sonos device")
        device.hostname = "kitchen.lan"
        #expect(device.displayName == "kitchen")
        device.services = [BonjourService(name: "6DEAD620C697EBE7-0271519D62B1", type: "_hap._tcp",
                                          host: "x.local", port: 1, txt: [:])]
        #expect(device.displayName == "kitchen")
        device.customName = "Kitchen Speaker"
        #expect(device.displayName == "Kitchen Speaker")
    }

    @Test func advertisedMACRejectsRandomisedIDs() {
        var device = Device(ip: IPv4(10, 0, 0, 5), mac: nil)
        device.services = [BonjourService(name: "TV", type: "_airplay._tcp", host: "tv.local", port: 7000,
                                          txt: ["deviceid": "E6:13:C8:A2:31:95"])]
        #expect(device.advertisedMAC == nil)
        device.services.append(BonjourService(name: "5032378C530A@Living Room", type: "_raop._tcp",
                                              host: "tv.local", port: 7000, txt: [:]))
        #expect(device.advertisedMAC == MACAddress("50:32:37:8c:53:0a"))
    }

    @Test func mergeKeepsAnnotations() {
        let earlier = Date(timeIntervalSince1970: 1_000)
        var stored = Device(ip: IPv4(10, 0, 0, 5), mac: nil, seen: earlier)
        stored.customName = "NAS"
        stored.isTrusted = true
        var fresh = Device(ip: IPv4(10, 0, 0, 6), mac: nil, seen: Date())
        fresh.reachability = .ping
        fresh.hostname = "nas.local"
        stored.merge(observation: fresh)
        #expect(stored.customName == "NAS")
        #expect(stored.isTrusted)
        #expect(stored.ip == IPv4(10, 0, 0, 6))
        #expect(stored.firstSeen == earlier)
        #expect(stored.isOnline)
    }

    @Test func csvExportEscapes() {
        var device = Device(ip: IPv4(10, 0, 0, 5), mac: MACAddress("00:11:22:33:44:55"))
        device.customName = #"Bob's "Office", PC"#
        let csv = ScanExporter.csv([device])
        let lines = csv.split(separator: "\r\n")
        #expect(lines.count == 2)
        #expect(lines[1].hasPrefix(#""Bob's ""Office"", PC",10.0.0.5,00:11:22:33:44:55"#))
    }

    @Test func csvExportNeutralisesFormulas() {
        var device = Device(ip: IPv4(10, 0, 0, 5), mac: nil)
        device.customName = "=HYPERLINK(\"http://x\")"
        let lines = ScanExporter.csv([device]).split(separator: "\r\n")
        #expect(lines[1].hasPrefix(#""'=HYPERLINK(""http://x"")",10.0.0.5"#))
    }

    @Test func jsonRoundTrip() throws {
        var device = Device(ip: IPv4(10, 0, 0, 5), mac: MACAddress("00:11:22:33:44:55"))
        device.openPorts = [22, 80]
        let data = try ScanExporter.json([device])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([Device].self, from: data)
        #expect(decoded.first?.mac == device.mac)
        #expect(decoded.first?.openPorts == [22, 80])
    }
}
