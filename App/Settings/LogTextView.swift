import AppKit
import SwiftUI

/// The log's lines in a read-only, selectable text view that follows the newest one.
/// An `NSTextView` that edits only the lines that changed: one `Text` holding every
/// line was laid out again for each new one, which held up the main thread for about
/// 0.3 s a line once the log was full.
internal struct LogTextView: NSViewRepresentable {
    let entries: [LogEntry]

    func makeCoordinator() -> LogTextRenderer { LogTextRenderer() }

    func makeNSView(context _: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.textContainerInset = NSSize(width: 4, height: 8)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView,
              let storage = textView.textStorage,
              context.coordinator.update(storage, to: entries) else { return }
        textView.scrollToEndOfDocument(nil)
    }
}

/// Keeps a text storage in step with the log store: drops the lines the store trimmed
/// from its start and appends the new ones, leaving the rest alone.
@MainActor
internal final class LogTextRenderer {
    private struct Line {
        let id: UUID
        let length: Int
    }

    /// The lines in the storage, oldest first.
    private var lines: [Line] = []
    private let format: @MainActor (LogEntry) -> NSAttributedString

    init(format: @escaping @MainActor (LogEntry) -> NSAttributedString = LogTextRenderer.attributedLine) {
        self.format = format
    }

    /// Makes `storage` show `entries`. Returns false when it already did.
    @discardableResult
    func update(_ storage: NSMutableAttributedString, to entries: [LogEntry]) -> Bool {
        let trimmed = trimmedLineCount(for: entries)
        let kept = lines.count - trimmed
        guard trimmed > 0 || kept < entries.count else { return false }

        if trimmed > 0 {
            // An edit of its own: in one with the append, the edited range is the whole
            // text, and the text view drops the user's selection.
            let length = lines.prefix(trimmed).reduce(0) { $0 + $1.length }
            storage.deleteCharacters(in: NSRange(location: 0, length: length))
            lines.removeFirst(trimmed)
        }
        storage.beginEditing()
        for entry in entries.dropFirst(kept) {
            let line = format(entry)
            storage.append(line)
            lines.append(Line(id: entry.id, length: line.length))
        }
        storage.endEditing()
        return true
    }

    /// How many of the oldest lines are no longer in `entries`: all of them unless the
    /// rest are exactly how `entries` starts.
    private func trimmedLineCount(for entries: [LogEntry]) -> Int {
        guard let first = entries.first,
              let start = lines.firstIndex(where: { $0.id == first.id }) else { return lines.count }
        let kept = lines.count - start
        guard kept <= entries.count, entries[kept - 1].id == lines.last?.id else { return lines.count }
        return start
    }

    static func attributedLine(for entry: LogEntry) -> NSAttributedString {
        let time = entry.date.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3)))
        let category = entry.category.padding(toLength: 5, withPad: " ", startingAt: 0)
        let level = entry.level.padding(toLength: 5, withPad: " ", startingAt: 0)
        let size = NSFont.preferredFont(forTextStyle: .caption1).pointSize
        return NSAttributedString(
            string: "\(time)  \(category)  \(level)  \(entry.message)\n",
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
                .foregroundColor: color(for: entry.level)
            ]
        )
    }

    private static func color(for level: String) -> NSColor {
        switch level {
        case "ERROR", "FAULT": return .systemRed
        case "WARN": return .systemYellow
        default: return .labelColor
        }
    }
}
