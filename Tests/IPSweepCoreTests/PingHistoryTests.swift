//
//  PingHistoryTests.swift
//  IPSweepCoreTests · IPSweep
//
//  Tests for live-ping grading, the eero classification and the editable Type and Location.
//

import Foundation
import Testing
@testable import IPSweepCore

@Suite("Ping history and device details")
struct PingHistoryTests {
    private func history(_ samples: [TimeInterval?]) -> PingHistory {
        var history = PingHistory()
        samples.forEach { history.record($0) }
        return history
    }

    @Test func gradesLatency() {
        #expect(LatencyGrade(0.009) == .good)
        #expect(LatencyGrade(0.149) == .fair)
        #expect(LatencyGrade(0.250) == .poor)
    }

    @Test func oneSpikeDoesNotChangeTheGrade() throws {
        // Real capture from an eero mesh: every node slowed in the same round.
        let spiked = history([0.008, 0.007, 0.300])
        #expect(spiked.lastRTT == 0.300)
        #expect(LatencyGrade(try #require(spiked.smoothedRTT)) == .good)
        let sustained = history([0.008, 0.300, 0.310])
        #expect(LatencyGrade(try #require(sustained.smoothedRTT)) == .poor)
    }

    @Test func countsConsecutiveMisses() {
        #expect(history([0.01, nil]).consecutiveMisses == 1)
        #expect(history([0.01, nil, nil]).consecutiveMisses == PingHistory.lostAfterMisses)
        #expect(history([nil, nil, 0.01]).consecutiveMisses == 0)
        #expect(history([nil, 0.01]).hasEverReplied)
    }

    @Test func lossIsOnlyPoorWithEnoughSamples() {
        #expect(history([0.01, 0.01]).lossGrade == nil)
        // One miss in three rounds is 33 %, but too little history to call it bad.
        #expect(history([0.01, nil, 0.01]).lossGrade == .fair)
        let flaky = history(Array(repeating: 0.01, count: 7) + [nil, nil, nil])
        #expect(flaky.lossGrade == .poor)
    }

    @Test func keepsCapacitySamples() {
        let full = history(Array(repeating: 0.01, count: PingHistory.capacity + 5))
        #expect(full.samples.count == PingHistory.capacity)
        #expect(full.pulses == PingHistory.capacity + 5)
    }

    @Test func eeroSatellitesAreAccessPoints() {
        var node = Device(ip: IPv4(192, 168, 7, 41), mac: MACAddress("f8:bb:bf:00:00:01"))
        node.vendor = "eero"
        node.services = [BonjourService(name: "eero", type: "_matter._tcp", host: "eero.local", port: 5540, txt: [:])]
        #expect(DeviceClassifier.classify(node) == .accessPoint)
        node.isGateway = true
        #expect(DeviceClassifier.classify(node) == .router)
    }

    @Test func customKindWinsAndSurvivesScans() {
        var device = Device(ip: IPv4(10, 0, 0, 2), mac: MACAddress("00:11:22:33:44:55"))
        device.vendor = "Apple"
        device.customKind = .nas
        #expect(DeviceClassifier.classify(device) == .nas)
        var observed = Device(ip: IPv4(10, 0, 0, 3), mac: device.mac)
        observed.kind = .computer
        device.merge(observation: observed)
        #expect(device.kind == .nas)
    }

    @Test func detailsRoundTripThroughStorageAndExport() throws {
        var device = Device(ip: IPv4(10, 0, 0, 2), mac: MACAddress("00:11:22:33:44:55"))
        device.customName = "Office eero"
        device.customKind = .accessPoint
        device.location = "Office"
        let decoded = try JSONDecoder().decode(Device.self, from: JSONEncoder().encode(device))
        #expect(decoded.customKind == .accessPoint)
        #expect(decoded.location == "Office")

        var records = [device.id: Device(ip: device.ip, mac: device.mac)]
        DeviceAnnotation.apply(try DeviceAnnotation.decode(DeviceAnnotation.export([device])), to: &records)
        let applied = try #require(records[device.id])
        #expect(applied.customName == "Office eero")
        #expect(applied.customKind == .accessPoint)
        #expect(applied.kind == .accessPoint)
        #expect(applied.location == "Office")
    }

    @Test func nameFieldStoresOnlyRealRenames() {
        var device = Device(ip: IPv4(10, 0, 0, 2), mac: MACAddress("00:11:22:33:44:55"))
        device.hostname = "eero-office.lan"
        device.customName = "Office"
        #expect(device.detectedName == "eero-office")
        #expect(Device.customName(from: "eero-office", detected: device.detectedName) == nil)
        #expect(Device.customName(from: "  ", detected: device.detectedName) == nil)
        #expect(Device.customName(from: " Office AP ", detected: device.detectedName) == "Office AP")
    }

    @Test func olderRecordsWithoutDetailsStillLoad() throws {
        let json = #"{"id":"mac:00:11:22:33:44:55","ip":"10.0.0.2","customName":"NAS"}"#
        let device = try JSONDecoder().decode(Device.self, from: Data(json.utf8))
        #expect(device.customName == "NAS")
        #expect(device.customKind == nil)
        #expect(device.location == nil)
    }
}

@Suite("Names export compatibility")
struct AnnotationCompatibilityTests {
    @Test func unknownTypeFromNewerBuildIsDropped() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><array><dict>
        <key>ip</key><string>10.0.0.2</string><key>name</key><string>Hub</string>
        <key>kind</key><string>hologram</string>
        <key>isTrusted</key><true/><key>isHidden</key><false/><key>isWatched</key><false/>
        </dict></array></plist>
        """
        let decoded = try DeviceAnnotation.decode(Data(plist.utf8))
        #expect(decoded.first?.name == "Hub")
        #expect(decoded.first?.kind == nil)
    }
}
