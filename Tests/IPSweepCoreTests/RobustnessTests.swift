//
//  RobustnessTests.swift
//  IPSweepCoreTests · IPSweep
//
//  Routing-dump parsing and hostile or truncated input for the network parsers.
//

import Darwin
import Foundation
import Testing
@testable import IPSweepCore

@Suite("Parser robustness")
struct RobustnessTests {
    /// Builds one rt_msghdr record followed by the given sockaddrs, padded to 4 bytes.
    private func routeMessage(addrs: Int32, index: UInt16, sockaddrs: [[UInt8]]) -> [UInt8] {
        var header = rt_msghdr()
        header.rtm_addrs = addrs
        header.rtm_index = index
        var body: [UInt8] = []
        for sa in sockaddrs {
            body += sa
            body += [UInt8](repeating: 0, count: (4 - sa.count % 4) % 4)
            if sa.isEmpty { body += [0, 0, 0, 0] }
        }
        header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + body.count)
        let headerBytes = withUnsafeBytes(of: header) { Array($0) }
        return headerBytes + body
    }

    @Test func walksRoutingDump() {
        let dst: [UInt8] = [16, UInt8(AF_INET), 0, 0, 192, 168, 1, 7, 0, 0, 0, 0, 0, 0, 0, 0]
        let link: [UInt8] = [20, UInt8(AF_LINK), 5, 0, 6, 3, 6, 0] + Array("en0".utf8) + [0xa4, 0x83, 0xe7, 1, 2, 3]
        let arp = routeMessage(addrs: RTA_DST | RTA_GATEWAY, index: 5, sockaddrs: [dst, link])

        let zero: [UInt8] = [16, UInt8(AF_INET), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        let gw: [UInt8] = [16, UInt8(AF_INET), 0, 0, 192, 168, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0]
        let route = routeMessage(addrs: RTA_DST | RTA_GATEWAY | RTA_NETMASK, index: 5, sockaddrs: [zero, gw, []])

        let messages = RoutingTable.parse(arp + route)
        #expect(messages.count == 2)
        #expect(messages[0].interfaceIndex == 5)
        #expect(messages[0].addresses[Int(RTAX_DST)].flatMap(SocketAddressParser.ipv4Address) == IPv4(192, 168, 1, 7))
        #expect(messages[0].addresses[Int(RTAX_GATEWAY)].flatMap(SocketAddressParser.linkLayerAddress)
                == MACAddress("a4:83:e7:01:02:03"))
        #expect(messages[1].addresses[Int(RTAX_GATEWAY)].flatMap(SocketAddressParser.ipv4Address) == IPv4(192, 168, 1, 1))
    }

    @Test func routingDumpStopsAtBadLengths() {
        var record = routeMessage(addrs: 0, index: 1, sockaddrs: [])
        record[0] = 0xFF // claims more bytes than exist
        record[1] = 0xFF
        #expect(RoutingTable.parse(record).isEmpty)
        #expect(RoutingTable.parse([1, 2, 3]).isEmpty)
    }

    @Test(arguments: [[UInt8](), [0x00], [UInt8](repeating: 0xFF, count: 13),
                      [UInt8](repeating: 0x41, count: 60), [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xC0]])
    func netbiosRejectsGarbage(_ bytes: [UInt8]) {
        #expect(NetBIOS.parse(bytes) == nil)
    }

    @Test func netbiosTruncatedNameTable() {
        var reply: [UInt8] = [0, 1, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0xC0, 0x0C]
        reply += [0, 0x21, 0, 1, 0, 0, 0, 0, 0, 0x41]
        reply += [5] + Array("TRUNC".utf8) // claims 5 names, supplies a fragment
        #expect(NetBIOS.parse(reply) == nil)
    }

    @Test func icmpRejectsTruncated() {
        #expect(!ICMPPinger.isEchoReply([]))
        #expect(!ICMPPinger.isEchoReply([0x45, 0, 0, 0]))
        #expect(!ICMPPinger.isEchoReply(ArraySlice([0x4F] + [UInt8](repeating: 0, count: 59))))
        #expect(!ICMPPinger.isEchoReply([0, 0, 0, 0, 0, 0, 0, 0]))
    }

    @Test func ssdpHeaderEdgeCases() {
        #expect(SSDP.parseHeaders("").isEmpty)
        #expect(SSDP.parseHeaders("HTTP/1.1 200 OK\r\n: novalue\r\nNOCOLON\r\n").isEmpty)
        #expect(SSDP.firstElement("a", in: "<a>unterminated") == nil)
    }

    @Test func subnetDecodingClampsPrefix() throws {
        let json = Data(#"{"network":"10.0.0.0","prefixLength":99}"#.utf8)
        let subnet = try JSONDecoder().decode(IPv4Subnet.self, from: json)
        #expect(subnet.prefixLength == 32)
    }
}
