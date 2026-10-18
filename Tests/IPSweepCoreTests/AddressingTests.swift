//
//  AddressingTests.swift
//  IPSweepCoreTests · IPSweep
//
//  Tests for IPv4, subnet and MAC address parsing and arithmetic.
//

import Testing
@testable import IPSweepCore

@Suite("IPv4 and subnets")
struct IPv4Tests {
    @Test func parsesAndFormats() throws {
        let ip = try #require(IPv4("192.168.1.42"))
        #expect(ip.raw == 0xC0A8_012A)
        #expect(ip.description == "192.168.1.42")
        #expect(IPv4("256.1.1.1") == nil)
        #expect(IPv4("not an ip") == nil)
    }

    @Test func classifiesPrivateRanges() {
        #expect(IPv4(10, 0, 0, 1).isPrivate)
        #expect(IPv4(172, 16, 5, 1).isPrivate)
        #expect(IPv4(172, 31, 255, 1).isPrivate)
        #expect(!IPv4(172, 32, 0, 1).isPrivate)
        #expect(IPv4(192, 168, 0, 1).isPrivate)
        #expect(IPv4(169, 254, 3, 4).isLinkLocal)
        #expect(!IPv4(8, 8, 8, 8).isPrivate)
    }

    @Test func subnetMath() throws {
        let subnet = try #require(IPv4Subnet(cidr: "192.168.4.38/22"))
        #expect(subnet.network == IPv4(192, 168, 4, 0))
        #expect(subnet.broadcast == IPv4(192, 168, 7, 255))
        #expect(subnet.netmask == IPv4(255, 255, 252, 0))
        #expect(subnet.hostCount == 1022)
        #expect(subnet.hosts.count == 1022)
        #expect(subnet.hosts.first == IPv4(192, 168, 4, 1))
        #expect(subnet.hosts.last == IPv4(192, 168, 7, 254))
        #expect(subnet.contains(IPv4(192, 168, 7, 1)))
        #expect(!subnet.contains(IPv4(192, 168, 8, 1)))
        #expect(subnet.description == "192.168.4.0/22")
    }

    @Test func netmaskInitAndEdgePrefixes() throws {
        let subnet = IPv4Subnet(address: IPv4(10, 1, 2, 3), netmask: IPv4(255, 255, 255, 0))
        #expect(subnet.prefixLength == 24)
        #expect(try #require(IPv4Subnet(cidr: "10.0.0.5/32")).hosts == [IPv4(10, 0, 0, 5)])
        #expect(try #require(IPv4Subnet(cidr: "10.0.0.4/31")).hosts.count == 2)
        #expect(IPv4Subnet(cidr: "10.0.0.0/33") == nil)
        #expect(IPv4Subnet(cidr: "10.0.0.0/8/1") == nil)
    }
}

@Suite("MAC addresses")
struct MACAddressTests {
    @Test(arguments: ["a4:83:e7:01:02:03", "A4-83-E7-01-02-03", "a483e7010203", "a483.e701.0203"])
    func parsesFormats(_ text: String) throws {
        #expect(try #require(MACAddress(text)).description == "a4:83:e7:01:02:03")
    }

    @Test func acceptsArpShortGroups() throws {
        #expect(try #require(MACAddress("f0:b3:ec:5:d4:ed")).description == "f0:b3:ec:05:d4:ed")
    }

    @Test func rejectsMalformed() {
        #expect(MACAddress("a4:83:e7:01:02") == nil)
        #expect(MACAddress("zz:83:e7:01:02:03") == nil)
        #expect(MACAddress("a4:83:e7:01:02:033") == nil)
    }

    @Test func flags() throws {
        let mac = try #require(MACAddress("a4:83:e7:01:02:03"))
        #expect(mac.oui == 0xA483E7)
        #expect(!mac.isLocallyAdministered)
        #expect(try #require(MACAddress("e2:dc:d1:17:b9:76")).isLocallyAdministered)
        #expect(try #require(MACAddress("01:00:5e:00:00:fb")).isMulticast)
        #expect(try #require(MACAddress("ff:ff:ff:ff:ff:ff")).isBroadcast)
    }
}
