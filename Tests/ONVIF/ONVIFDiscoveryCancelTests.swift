@testable import LemurCam
import XCTest

internal final class ONVIFDiscoveryCancelTests: XCTestCase {
    /// A scan that was cancelled went on to its end, and whoever waited for it with it.
    func testACancelledScanStopsCollectingReplies() {
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        defer { close(sock) }
        var timeout = timeval(tv_sec: 0, tv_usec: 10_000)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var checks = 0

        let started = ContinuousClock.now
        let found = ONVIFDiscovery.collectResponses(sock, messageID: "uuid:test") {
            checks += 1
            return checks > 3
        }
        XCTAssertTrue(found.isEmpty)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2))
    }
}
