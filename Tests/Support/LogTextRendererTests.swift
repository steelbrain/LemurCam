import AppKit
@testable import LemurCam
import XCTest

/// Pins that the Logs pane touches only the lines that changed. It used to format and
/// lay out all 1,000 stored lines again for every new one, about 0.3 s each time.
@MainActor
internal final class LogTextRendererTests: XCTestCase {
    private var formatted: [String] = []
    private let storage = NSMutableAttributedString()

    private func makeRenderer() -> LogTextRenderer {
        LogTextRenderer { [weak self] entry in
            self?.formatted.append(entry.message)
            return NSAttributedString(string: entry.message + "\n")
        }
    }

    private func entries(_ messages: [String]) -> [LogEntry] {
        messages.map { LogEntry(date: Date(), category: "app", level: "INFO", message: $0) }
    }

    func testANewLineFormatsOnlyThatLine() {
        let renderer = makeRenderer()
        let all = entries(["a", "b", "c"])
        XCTAssertTrue(renderer.update(storage, to: Array(all.prefix(2))))
        formatted = []

        XCTAssertTrue(renderer.update(storage, to: all))
        XCTAssertEqual(formatted, ["c"])
        XCTAssertEqual(storage.string, "a\nb\nc\n")
        XCTAssertFalse(renderer.update(storage, to: all), "nothing changed")
        XCTAssertEqual(formatted, ["c"])
    }

    /// A full store drops its oldest line for each new one.
    func testAFullStoresTrimmedLinesGoAndTheRestStay() {
        let renderer = makeRenderer()
        let all = entries(["first", "b", "c", "d"])
        renderer.update(storage, to: Array(all.prefix(3)))
        formatted = []

        XCTAssertTrue(renderer.update(storage, to: Array(all.dropFirst())))
        XCTAssertEqual(formatted, ["d"])
        XCTAssertEqual(storage.string, "b\nc\nd\n")
    }

    /// Once the store was full, every new line took away what the user had selected.
    func testATrimmedLineLeavesTheSelectionOnItsText() throws {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let shown = try XCTUnwrap(textView.textStorage)
        let renderer = makeRenderer()
        let all = entries(["first", "second", "third", "fourth"])
        renderer.update(shown, to: Array(all.prefix(3)))
        textView.setSelectedRange((shown.string as NSString).range(of: "second"))

        XCTAssertTrue(renderer.update(shown, to: Array(all.dropFirst())))

        XCTAssertEqual(shown.string, "second\nthird\nfourth\n")
        XCTAssertEqual((shown.string as NSString).substring(with: textView.selectedRange()), "second")
    }

    func testClearingAndStartingOver() {
        let renderer = makeRenderer()
        renderer.update(storage, to: entries(["a", "b"]))

        XCTAssertTrue(renderer.update(storage, to: []))
        XCTAssertEqual(storage.string, "")
        XCTAssertFalse(renderer.update(storage, to: []))

        XCTAssertTrue(renderer.update(storage, to: entries(["x", "y"])))
        XCTAssertEqual(storage.string, "x\ny\n")
    }

    /// More lines than the store holds arrived between two updates.
    func testEntirelyNewLinesReplaceTheOldOnes() {
        let renderer = makeRenderer()
        renderer.update(storage, to: entries(["a", "b"]))
        XCTAssertTrue(renderer.update(storage, to: entries(["c", "d", "e"])))
        XCTAssertEqual(storage.string, "c\nd\ne\n")
    }

    func testALineShowsItsCategoryLevelAndMessage() {
        let entry = LogEntry(date: Date(), category: "app", level: "WARN", message: "careful")
        let line = LogTextRenderer.attributedLine(for: entry)
        XCTAssertTrue(line.string.hasSuffix("  app    WARN   careful\n"), line.string)
        XCTAssertEqual(line.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .systemYellow)
    }
}
