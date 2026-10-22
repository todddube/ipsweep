//
//  ParityTests.swift
//  IPSweepCoreTests · IPSweep
//
//  Tests for ranges, SNMP, DHCP leases, IPv6 parsing, registries, lists and annotations.
//

import Darwin
import Foundation
import Testing
@testable import IPSweepCore

@Suite("Ranges")
struct RangeTests {
    @Test func parsesForms() throws {
        let cidr = try #require(IPv4Range("192.168.1.0/24"))
        #expect(cidr.lower == IPv4(192, 168, 1, 1) && cidr.upper == IPv4(192, 168, 1, 254))
        #expect(cidr.count == 254)
        #expect(cidr.description == "192.168.1.0/24")

        let full = try #require(IPv4Range("10.0.0.20 - 10.0.1.5"))
        #expect(full.count == 242)
        #expect(full.description == "10.0.0.20-10.0.1.5")

        let short = try #require(IPv4Range("10.0.0.20-80"))
        #expect(short.upper == IPv4(10, 0, 0, 80))
        #expect(IPv4Range("10.0.0.80-20")?.lower == IPv4(10, 0, 0, 20))

        #expect(IPv4Range("10.0.0.7")?.count == 1)
        #expect(IPv4Range("10.0.0.7-300") == nil)
        #expect(IPv4Range("nope") == nil)
        #expect(IPv4Range("1.2.3.4-5-6") == nil)
        #expect(IPv4Range("0.0.0.0-0.0.0.1")?.description == "0.0.0.0-0.0.0.1")
    }

    @Test func combinesRanges() throws {
        let ranges = [try #require(IPv4Range("10.0.0.1-10")), try #require(IPv4Range("10.0.0.5-12"))]
        #expect(ranges.hosts.count == 12)
        #expect(ranges.contains(IPv4(10, 0, 0, 11)))
        #expect(!ranges.contains(IPv4(10, 0, 0, 13)))
    }

    @Test func decodingNormalisesOrder() throws {
        let json = Data(#"{"lower":"10.0.0.9","upper":"10.0.0.1"}"#.utf8)
        let range = try JSONDecoder().decode(IPv4Range.self, from: json)
        #expect(range.count == 9)
    }
}

@Suite("Identification protocols")
struct IdentificationTests {
    @Test func snmpRequestEncoding() {
        let packet = SNMP.request(id: 1, community: "public")
        #expect(packet.first == 0x30)
        #expect(Int(packet[1]) == packet.count - 2)
        // version 0, then the community string.
        #expect(Array(packet[2..<5]) == [0x02, 0x01, 0x00])
        #expect(Array(packet[5..<13]) == [0x04, 0x06] + Array("public".utf8))
        #expect(SNMP.integer(128) == [0x02, 0x02, 0x00, 0x80])
        #expect(SNMP.integer(-1) == [0x02, 0x01, 0xFF])
    }

    @Test func snmpResponseParsing() throws {
        let bind = { (oid: [UInt8], text: String) in
            SNMP.tlv(0x30, SNMP.tlv(0x06, oid) + SNMP.tlv(0x04, Array(text.utf8)))
        }
        let bindings = bind(SNMP.sysDescr, "HP ETHERNET MULTI-ENVIRONMENT") + bind(SNMP.sysName, "NPI2A1B3C")
        let pdu = SNMP.tlv(0xA2, SNMP.integer(7) + SNMP.integer(0) + SNMP.integer(0) + SNMP.tlv(0x30, bindings))
        let message = SNMP.tlv(0x30, SNMP.integer(0) + SNMP.tlv(0x04, Array("public".utf8)) + pdu)
        let info = try #require(SNMP.parse(message))
        #expect(info.name == "NPI2A1B3C")
        #expect(info.description == "HP ETHERNET MULTI-ENVIRONMENT")
        #expect(SNMP.parse(Array(message.prefix(20))) == nil)
        #expect(SNMP.parse([]) == nil)
        #expect(SNMP.parse([0x30, 0x84, 0xFF, 0xFF, 0xFF, 0xFF]) == nil)
        #expect(SNMP.parse([0x30, 0x05, 0x02]) == nil)
        #expect(SNMP.parse([0x30, 0x82, 0xFF]) == nil)
        #expect(SNMP.tlv(0x04, [UInt8](repeating: 0, count: 70_000)).prefix(4) == [0x04, 0x83, 0x01, 0x11])
        #expect(SNMP.query([IPv4(127, 0, 0, 1)], community: String(repeating: "x", count: 300), timeout: 0.1).isEmpty)
        #expect(DeviceClassifier.kind(forSNMP: "hp ethernet multi-environment, jetdirect") == .printer)
        #expect(DeviceClassifier.kind(forSNMP: "routeros rb4011") == .router)
    }

    @Test func dhcpLeaseParsing() {
        let text = """
        {
        \tname=raspberrypi
        \tip_address=192.168.2.3
        \thw_address=1,b8:27:eb:1:2:3
        \tidentifier=1,b8:27:eb:1:2:3
        \tlease=0x65f0a1b2
        }
        {
        \tip_address=192.168.2.4
        \thw_address=1,0:11:22:33:44:55
        }
        """
        let leases = DHCPLeases.parse(text)
        #expect(leases.count == 2)
        #expect(leases[0].name == "raspberrypi")
        #expect(leases[0].mac == MACAddress("b8:27:eb:01:02:03"))
        #expect(leases[1].ip == IPv4(192, 168, 2, 4))
        #expect(leases[1].name == nil)
        #expect(DHCPLeases.parse("{\nip_address=10.0.0.2\nhw_address=1,a4:83:e7:1:2:3\n}").first?.mac
                == MACAddress("a4:83:e7:01:02:03"))
    }

    @Test func ipv6SockaddrParsing() {
        var bytes = [UInt8](repeating: 0, count: 28)
        bytes[0] = 28
        bytes[1] = UInt8(AF_INET6)
        // fe80:0004::1 — the kernel's embedded scope ID (4) must be dropped.
        bytes[8] = 0xFE; bytes[9] = 0x80; bytes[11] = 0x04; bytes[23] = 0x01
        #expect(SocketAddressParser.ipv6Address(bytes) == "fe80::1")
        #expect(SocketAddressParser.ipv6Address([UInt8](repeating: 0, count: 8)) == nil)
    }

    @Test func registryLookupPrefersLongestBlock() throws {
        let csv = """
        Registry,Assignment,Organization Name,Organization Address
        MA-L,70B3D5,IEEE Registration Authority,Piscataway
        MA-M,70B3D51,Medium Widgets,Somewhere
        MA-S,70B3D5123,Tiny Widgets,Somewhere
        IAB,0050C2001,Old Block Ltd,Somewhere
        """
        let db = VendorDatabase(table: VendorDatabase.parse(csv: csv))
        #expect(db.count == 4)
        #expect(db.vendor(for: try #require(MACAddress("70:b3:d5:12:30:01"))) == "Tiny Widgets")
        #expect(db.vendor(for: try #require(MACAddress("70:b3:d5:1f:00:01"))) == "Medium Widgets")
        #expect(db.vendor(for: try #require(MACAddress("70:b3:d5:f0:00:01"))) == "IEEE Registration Authority")
        #expect(db.vendor(for: try #require(MACAddress("00:50:c2:00:10:01"))) == "Old Block")
    }
}

@Suite("Lists and annotations")
struct ListTests {
    @Test func parsesDeviceLists() {
        let entries = DeviceList.parse("""
        # office gear
        192.168.1.20, aa:bb:cc:dd:ee:ff, Garage camera
        192.168.1.21\tNAS box
        not-an-ip whatever

        192.168.1.22
        """)
        #expect(entries.count == 3)
        #expect(entries[0].mac == MACAddress("aa:bb:cc:dd:ee:ff"))
        #expect(entries[0].name == "Garage camera")
        #expect(entries[1].mac == nil && entries[1].name == "NAS box")
        #expect(entries[2].name == nil)
    }

    @Test func annotationsRoundTrip() throws {
        var named = Device(ip: IPv4(10, 0, 0, 2), mac: MACAddress("00:11:22:33:44:55"))
        named.customName = "Printer"
        named.isWatched = true
        let plain = Device(ip: IPv4(10, 0, 0, 3), mac: nil)
        let data = try DeviceAnnotation.export([named, plain])
        let decoded = try DeviceAnnotation.decode(data)
        #expect(decoded.count == 1)

        // The device moved IP on the other Mac; the MAC still matches.
        var target = Device(ip: IPv4(10, 0, 0, 9), mac: MACAddress("00:11:22:33:44:55"))
        target.notes = "kept"
        var records = [target.id: target]
        #expect(DeviceAnnotation.apply(decoded, to: &records) == 1)
        #expect(records[target.id]?.customName == "Printer")
        #expect(records[target.id]?.isWatched == true)
        #expect(records[target.id]?.notes == "kept")
    }

    @Test func oldHistoryRecordsStillDecode() throws {
        // A record written before snmp, ipv6, isWatched and isManual existed.
        let json = Data("""
        {"id":"ip:10.0.0.5","ip":"10.0.0.5","services":[],"openPorts":[],"reachability":"ping",
         "kind":"someFutureKind","isGateway":false,"isThisMac":false,"isTrusted":true,"isHidden":false,
         "firstSeen":"2026-01-01T00:00:00Z","lastSeen":"2026-01-02T00:00:00Z"}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let device = try decoder.decode(Device.self, from: json)
        #expect(device.isTrusted)
        #expect(!device.isWatched && !device.isManual)
        #expect(device.ipv6.isEmpty)
        #expect(device.kind == .unknown)
    }

    @Test func tsvAndListExports() {
        var device = Device(ip: IPv4(10, 0, 0, 5), mac: MACAddress("00:11:22:33:44:55"))
        device.customName = "Tab\there"
        let tsv = ScanExporter.tsv([device]).split(separator: "\n")
        #expect(tsv.count == 2)
        #expect(tsv[1].hasPrefix("Tab here\t10.0.0.5\t00:11:22:33:44:55"))
        let list = ScanExporter.list([device, Device(ip: IPv4(10, 0, 0, 6), mac: nil)])
        let parsed = DeviceList.parse(list)
        #expect(parsed.first?.mac == MACAddress("00:11:22:33:44:55"))
        // A fallback label is never exported as a name.
        #expect(parsed.last?.name == nil)
    }
}
