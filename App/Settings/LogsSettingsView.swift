import AppKit
import SwiftUI

internal struct LogsSettingsView: View {
    private let store = LogStore.shared

    var body: some View {
        VStack(spacing: 0) {
            LogTextView(entries: store.entries)
            Divider()
            logToolbar
            logFooter
        }
    }

    private var logToolbar: some View {
        HStack {
            Text("\(store.entries.count) entries")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Copy All") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(formattedLog, forType: .string)
            }
            .disabled(store.entries.isEmpty)
            Button("Clear") {
                store.clear()
            }
        }
        .padding(8)
    }

    private var logFooter: some View {
        HStack {
            Text("Extension logs are visible in Console.app (filter by \"cam.lemur.app.extension\").")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
    }

    private var formattedLog: String {
        store.entries.map { entry in
            let ts = entry.date.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3)))
            return "[\(entry.category)] \(entry.level): \(ts) \(entry.message)"
        }
        .joined(separator: "\n")
    }
}
