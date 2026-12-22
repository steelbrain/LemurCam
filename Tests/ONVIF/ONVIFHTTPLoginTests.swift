@testable import LemurCam
import os
import XCTest

/// Some cameras refuse a wrong login with HTTP 401 and ask for an HTTP login in the same
/// reply. URLSession then sent the request, and the wrong login in it, once more, so each
/// attempt counted as two towards locking the account. A stub `URLProtocol` doesn't show
/// that, so the camera is a listener on 127.0.0.1.
internal final class ONVIFHTTPLoginTests: XCTestCase {
    private func requests(challenge: String) async throws -> (signed: Int, unsigned: Int, error: (any Error)?) {
        let listener = try SilentLoopbackListener()
        defer { listener.close() }
        let received = OSAllocatedUnfairLock<[String]>(initialState: [])
        listener.answerHTTP(
            with: "HTTP/1.1 401 Unauthorized\r\n\(challenge)Content-Length: 0\r\nConnection: close\r\n\r\n"
        ) { request in
            received.withLock { $0.append(request) }
        }
        let client = ONVIFClient(
            host: "127.0.0.1", port: listener.port, username: "admin", password: "wrong",
            configuration: .ephemeral
        )
        var thrown: (any Error)?
        do {
            _ = try await client.getStreamURI(profileToken: "main")
        } catch {
            thrown = error
        }
        let all = received.withLock { $0 }
        let signed = all.filter { $0.contains("UsernameToken") }.count
        return (signed, all.count - signed, thrown)
    }

    func testAWrongLoginIsSentOnceHoweverTheCameraRefusesIt() async throws {
        let plain = try await requests(challenge: "")
        XCTAssertEqual(plain.signed, 1)
        for challenge in ["Basic realm=\"cam\"", "Digest realm=\"cam\", nonce=\"abc\", qop=\"auth\""] {
            let refused = try await requests(challenge: "WWW-Authenticate: \(challenge)\r\n")

            XCTAssertEqual(refused.signed, 1, challenge)
            XCTAssertEqual(refused.unsigned, plain.unsigned, challenge)
            guard case ONVIFError.authenticationFailed? = refused.error else {
                XCTFail("expected a refused login, got \(String(describing: refused.error))")
                continue
            }
        }
    }
}
