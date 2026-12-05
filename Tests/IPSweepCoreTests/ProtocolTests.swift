//
//  ProtocolTests.swift
//  IPSweepCoreTests · IPSweep
//
//  Tests for wire formats: ICMP, NetBIOS, SSDP, Wake-on-LAN, ARP output and sockaddrs.
//

import Darwin
import Testing
@testable import IPSweepCore

@Suite("Wire formats")
struct ProtocolTests {
    @Test func icmpChecksumValidates() {
        let packet = ICMPPinger.echoRequest(identifier: 0x1234, sequence: 7)
        #expect(packet[0] == 8)
        // A packet carrying its own checksum sums to zero.
        #expect(ICMPPinger.checksum(packet) == 0)
    }

    @Test func icmpReplyMatchingSkipsIPHeader() {
        var reply = ICMPPinger.echoRequest(identifier: 1, sequence: 1)
        reply[0] = 0
        let ipHeader: [UInt8] = [0x45] + [UInt8](repeating: 0, count: 19)
        #expect(ICMPPinger.isEchoReply(ArraySlice(ipHeader + reply)))
        #expect(ICMPPinger.isEchoReply(ArraySlice(reply)))
        var foreign = reply
        foreign[10] = 0
        #expect(!ICMPPinger.isEchoReply(ArraySlice(foreign)))
    }

    @Test func icmpReplyMatchingChecksNonce() {
        var reply = ICMPPinger.echoRequest(identifier: 1, sequence: 1, nonce: 0x0102_0304_0506_0708)
        reply[0] = 0
        #expect(ICMPPinger.isEchoReply(ArraySlice(reply), nonce: 0x0102_0304_0506_0708))
        // Another sweep's reply to the same host carries a different nonce.
        #expect(!ICMPPinger.isEchoReply(ArraySlice(reply), nonce: 0x0102_0304_0506_0709))
        #expect(!ICMPPinger.isEchoReply(ArraySlice(reply.dropLast(3)), nonce: 0x0102_0304_0506_0708))
    }

    @Test func netbiosWildcardEncoding() {
        let encoded = NetBIOS.encodeName("*")
        #expect(encoded.count == 32)
        #expect(String(decoding: encoded, as: UTF8.self) == "CK" + String(repeating: "A", count: 30))
        let request = NetBIOS.request(transactionID: 0xBEEF)
        #expect(request.count == 50)
        #expect(Array(request.suffix(4)) == [0x00, 0x21, 0x00, 0x01])
    }

    @Test func netbiosParsesNodeStatus() throws {
        func entry(_ name: String, suffix: UInt8, group: Bool) -> [UInt8] {
            let padded = Array(name.utf8) + [UInt8](repeating: 0x20, count: 15 - name.utf8.count)
            return padded + [suffix, group ? 0x84 : 0x04, 0x00]
        }
        var reply: [UInt8] = [0xBE, 0xEF, 0x84, 0x00, 0, 0, 0, 1, 0, 0, 0, 0]
        reply += [0x20] + NetBIOS.encodeName("*") + [0x00]
        reply += [0x00, 0x21, 0x00, 0x01, 0, 0, 0, 0, 0x00, 0x41]
        reply += [3]
        reply += entry("WORKGROUP", suffix: 0x00, group: true)
        reply += entry("DESKTOP-ABC", suffix: 0x00, group: false)
        reply += entry("DESKTOP-ABC", suffix: 0x20, group: false)
        reply += [0x00, 0x1b, 0x63, 0x84, 0x45, 0xe6]
        let info = try #require(NetBIOS.parse(reply))
        #expect(info.name == "DESKTOP-ABC")
        #expect(info.workgroup == "WORKGROUP")
        #expect(info.mac == MACAddress("00:1b:63:84:45:e6"))
    }

    @Test func ssdpHeadersAndDescription() {
        let headers = SSDP.parseHeaders("HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.5:1400/xml/device_description.xml\r\nSERVER: Linux UPnP/1.0 Sonos/70.3\r\nST: upnp:rootdevice\r\n\r\n")
        #expect(headers["location"] == "http://192.168.1.5:1400/xml/device_description.xml")
        #expect(headers["server"] == "Linux UPnP/1.0 Sonos/70.3")
        let xml = "<root><device><friendlyName>Kitchen &amp; Den</friendlyName><modelName>One</modelName></device></root>"
        #expect(SSDP.firstElement("friendlyName", in: xml) == "Kitchen & Den")
        #expect(SSDP.firstElement("manufacturer", in: xml) == nil)
        #expect(SSDP.firstElement("a", in: "<a>&amp;lt;b&amp;gt; &lt;c&gt;</a>") == "&lt;b&gt; <c>")
    }

    @Test func wakeOnLANPacket() throws {
        let mac = try #require(MACAddress("00:11:22:33:44:55"))
        let packet = WakeOnLAN.magicPacket(for: mac)
        #expect(packet.count == 102)
        #expect(packet.prefix(6).allSatisfy { $0 == 0xFF })
        #expect(Array(packet[96..<102]) == mac.bytes)
    }

    @Test func parsesArpOutput() {
        let output = """
        ? (169.254.169.254) at (incomplete) on en1 [ethernet]
        ? (192.168.4.1) at f8:bb:bf:fc:ab:52 on en1 ifscope [ethernet]
        ? (192.168.4.38) at 1c:f6:4c:44:58:7e on en1 ifscope permanent [ethernet]
        ? (192.168.4.255) at ff:ff:ff:ff:ff:ff on en1 ifscope [ethernet]
        ? (224.0.0.251) at 1:0:5e:0:0:fb on en1 ifscope permanent [ethernet]
        """
        let entries = RoutingTable.parseARPOutput(output)
        #expect(entries.map(\.ip) == [IPv4(192, 168, 4, 1), IPv4(192, 168, 4, 38)])
        #expect(entries.last?.isPermanent == true)
    }

    @Test func sockaddrParsing() {
        let sdl: [UInt8] = [20, UInt8(AF_LINK), 5, 0, 6, 3, 6, 0] + Array("en0".utf8) + [0xa4, 0x83, 0xe7, 1, 2, 3]
        #expect(SocketAddressParser.linkLayerAddress(sdl) == MACAddress("a4:83:e7:01:02:03"))
        let incomplete: [UInt8] = [20, UInt8(AF_LINK), 5, 0, 6, 3, 0, 0] + Array("en0".utf8)
        #expect(SocketAddressParser.linkLayerAddress(incomplete) == nil)
        let sin: [UInt8] = [16, UInt8(AF_INET), 0, 0, 192, 168, 1, 1] + [UInt8](repeating: 0, count: 8)
        #expect(SocketAddressParser.ipv4Address(sin) == IPv4(192, 168, 1, 1))
        // Truncated netmask sockaddrs are zero-padded.
        #expect(SocketAddressParser.ipv4Address([0, 0, 0, 0, 255]) == IPv4(255, 0, 0, 0))
    }

    @Test func portListParsing() {
        #expect(KnownPorts.parse("22, 80 443,8000-8003") == [22, 80, 443, 8000, 8001, 8002, 8003])
        #expect(KnownPorts.parse("0, 9-3, abc, 70000") == [])
    }
}
