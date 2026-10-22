//
//  HistoryView.swift
//  IPSweep · IPSweep
//
//  The History window: a day-by-day log of devices arriving and leaving.
//

import IPSweepCore
import SwiftUI

/// Arrivals and departures, newest first, with a 24-hour summary at the top.
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var kind: DeviceEvent.Kind?
    @State private var query = ""
    @State private var confirmClear = false

    private var filtered: [DeviceEvent] {
        let text = query.trimmingCharacters(in: .whitespaces).lowercased()
        return model.events.reversed().filter { event in
            (kind == nil || event.kind == kind)
                && (text.isEmpty || event.name.lowercased().contains(text) || event.ip.description.contains(text))
        }
    }

    /// Events grouped by calendar day, newest day first.
    private var days: [(day: Date, events: [DeviceEvent])] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0] ?? []) }
    }

    var body: some View {
        List {
            Section { SummaryRow(events: model.events) }
            ForEach(days, id: \.day) { group in
                Section(group.day.formatted(date: .complete, time: .omitted)) {
                    ForEach(group.events) { event in EventRow(event: event) }
                }
            }
        }
        .overlay {
            if model.events.isEmpty {
                ContentUnavailableView("No History Yet", systemImage: "clock",
                                       description: Text("Arrivals and departures appear here after each scan."))
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Name or IP")
        .navigationTitle("History")
        .toolbar {
            Picker("Show", selection: $kind) {
                Text("All").tag(DeviceEvent.Kind?.none)
                Text("New").tag(DeviceEvent.Kind?.some(.discovered))
                Text("Arrived").tag(DeviceEvent.Kind?.some(.joined))
                Text("Left").tag(DeviceEvent.Kind?.some(.left))
            }
            .pickerStyle(.segmented)
            Button("Clear History…", role: .destructive) { confirmClear = true }
                .disabled(model.events.isEmpty)
        }
        .confirmationDialog("Clear the arrival and departure history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { model.clearHistory() }
        }
        .frame(minWidth: 460, minHeight: 360)
    }
}

/// What changed in the last 24 hours, with the busiest devices named.
private struct SummaryRow: View {
    let events: [DeviceEvent]

    var body: some View {
        let recent = events.filter { Date().timeIntervalSince($0.date) < 86_400 }
        let counts = Dictionary(grouping: recent, by: \.kind).mapValues(\.count)
        let names = Set(recent.filter { $0.kind == .discovered }.map(\.name)).sorted()
        VStack(alignment: .leading, spacing: 4) {
            Text("Last 24 hours").font(.headline)
            Text("\(counts[.discovered] ?? 0) new · \(counts[.joined] ?? 0) arrived · \(counts[.left] ?? 0) left")
                .foregroundStyle(.secondary)
            if !names.isEmpty {
                Text("New: " + names.prefix(6).joined(separator: ", ") + (names.count > 6 ? "…" : ""))
                    .font(.callout)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct EventRow: View {
    let event: DeviceEvent

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(event.name).lineLimit(1)
                Text("\(label) · \(event.ip.description)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(event.date.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private var label: String {
        switch event.kind {
        case .discovered: "First seen"
        case .joined: "Arrived"
        case .left: "Left"
        }
    }

    private var symbol: String {
        switch event.kind {
        case .discovered: "sparkles"
        case .joined: "arrow.down.right.circle"
        case .left: "arrow.up.left.circle"
        }
    }

    private var tint: Color {
        switch event.kind {
        case .discovered: .orange
        case .joined: .green
        case .left: .secondary
        }
    }
}
