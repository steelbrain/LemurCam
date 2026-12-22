import Foundation
@testable import LemurCam
import os
import XCTest

/// How `ONVIFClient`'s session meets a real connection: which delegate method macOS
/// asks about a certificate, where a redirect may lead, and a connection the camera
/// closed without saying so. The stubs show only the last; the others were found with a
/// server on this machine, and are pinned here by calling the delegate.
internal final class ONVIFTransportTests: XCTestCase {
    // MARK: - Certificates

    /// `URLSession.bytes(for:)` asks about the certificate through the task's delegate
    /// method only, so without it the user was never asked and a trusted one was refused.
    func testTheDelegateAnswersAboutACertificateForATask() throws {
        let delegate = ONVIFServerTrustDelegate(host: "192.0.2.10", pin: nil)
        let selector = #selector(URLSessionTaskDelegate.urlSession(_:task:didReceive:completionHandler:))
        XCTAssertTrue(delegate.responds(to: selector))

        let challenge = URLAuthenticationChallenge(
            protectionSpace: URLProtectionSpace(
                host: "192.0.2.10", port: 443, protocol: NSURLProtectionSpaceHTTPS, realm: nil,
                authenticationMethod: NSURLAuthenticationMethodClientCertificate
            ),
            proposedCredential: nil, previousFailureCount: 0, failureResponse: nil, error: nil,
            sender: UnusedChallengeSender()
        )
        let answer = OSAllocatedUnfairLock<URLSession.AuthChallengeDisposition?>(initialState: nil)
        delegate.urlSession(.shared, task: try task(to: "https://192.0.2.10/"), didReceive: challenge) { given, _ in
            answer.withLock { $0 = given }
        }
        XCTAssertEqual(answer.withLock { $0 }, .performDefaultHandling, "answered, as the session's method does")
    }

    // MARK: - Redirects

    /// The camera (or another device at its address) redirected the signed request, and
    /// it was sent again to whatever host it named, over plain HTTP too.
    func testARedirectToAnotherAddressIsRefused() throws {
        let from = "http://192.168.1.20/onvif/device_service"
        for target in [
            "http://203.0.113.5/onvif/device_service", "http://192.168.1.21/onvif/device_service",
            "http://192.168.1.20:8080/onvif/device_service", "https://192.168.1.20/onvif/device_service"
        ] {
            XCTAssertNil(try redirect(from: from, to: target), target)
        }
        XCTAssertNil(try redirect(from: "https://cam.local/onvif/media", to: "http://cam.local/onvif/media"))
    }

    func testARedirectToAnotherPathOnTheCameraIsFollowed() throws {
        let target = "http://192.168.1.20:80/onvif/device_service/"
        XCTAssertEqual(try redirect(from: "http://192.168.1.20/onvif/device_service", to: target), target)
    }

    /// A refused redirect is itself the reply: an error, not a document to parse.
    func testARedirectThatIsNotFollowedIsAnHTTPError() async throws {
        let host = "onvif-redirect-\(UUID().uuidString).test"
        ONVIFStubURLProtocol.register(host: host) { _, _ in ONVIFStubURLProtocol.Reply(status: 307) }
        defer { ONVIFStubURLProtocol.unregister(host: host) }

        do {
            _ = try await client(host).getStreamURI(profileToken: "main")
            XCTFail("expected an error")
        } catch ONVIFError.httpStatus(let status) {
            XCTAssertEqual(status, 307)
        }
    }

    // MARK: - Connections the camera closed

    /// Many cameras close the connection some time after each reply. The next request
    /// went out on it and failed with "The network connection was lost".
    func testARequestOnAConnectionTheCameraClosedIsSentAgainSignedAnew() async throws {
        let host = "onvif-closed-\(UUID().uuidString).test"
        let requests = CapturedBodies()
        ONVIFStubURLProtocol.register(host: host) { _, body in
            guard String(bytes: body, encoding: .utf8)?.contains("GetStreamUri") == true else {
                return ONVIFStubURLProtocol.Reply(status: 404)
            }
            requests.append(body)
            return requests.all.count == 1
                ? .failing(with: .networkConnectionLost) : ONVIFResolveFixture.streamURIReply("rtsp://192.0.2.10/main")
        }
        defer { ONVIFStubURLProtocol.unregister(host: host) }

        let uri = try await client(host).getStreamURI(profileToken: "main")

        XCTAssertEqual(uri, "rtsp://192.0.2.10/main")
        XCTAssertEqual(requests.all.count, 2)
        XCTAssertEqual(Set(requests.all.compactMap(nonce)).count, 2, "a camera may refuse a nonce it has seen")
    }

    func testAConnectionLostTwiceFailsTheRequest() async throws {
        let host = "onvif-lost-\(UUID().uuidString).test"
        let requests = CapturedBodies()
        ONVIFStubURLProtocol.register(host: host) { _, body in
            requests.append(body)
            return .failing(with: .networkConnectionLost)
        }
        defer { ONVIFStubURLProtocol.unregister(host: host) }

        do {
            _ = try await client(host).getStreamURI(profileToken: "main")
            XCTFail("expected an error")
        } catch let ONVIFError.networkError(_, code) {
            XCTAssertEqual(code, .networkConnectionLost)
        }
        XCTAssertEqual(requests.all.count, 2, "the first request, sent again once")
    }

    // MARK: - Helpers

    private func client(_ host: String) -> ONVIFClient {
        ONVIFClient(
            host: host, port: 80, username: "viewer", password: "pw",
            policy: .stubCamera, configuration: ONVIFStubURLProtocol.configuration()
        )
    }

    /// A task that is never started.
    private func task(to url: String) throws -> URLSessionTask {
        URLSession.shared.dataTask(with: try XCTUnwrap(URL(string: url)))
    }

    /// Where the delegate lets a redirect lead, nil when it refuses it.
    private func redirect(from: String, to target: String) throws -> String? {
        let origin = try XCTUnwrap(URL(string: from))
        let response = try XCTUnwrap(
            HTTPURLResponse(url: origin, statusCode: 307, httpVersion: nil, headerFields: ["Location": target])
        )
        let followed = OSAllocatedUnfairLock<URLRequest?>(initialState: nil)
        ONVIFServerTrustDelegate(host: origin.host() ?? "", pin: nil).urlSession(
            .shared, task: try task(to: from), willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: try XCTUnwrap(URL(string: target)))
        ) { request in
            followed.withLock { $0 = request }
        }
        return followed.withLock { $0 }?.url?.absoluteString
    }

    private func nonce(in body: Data) -> String? {
        var found: String?
        (try? ONVIFXML.parse(body))?.findElements(named: "Nonce") { found = $0.getText() }
        return found
    }
}

private final class UnusedChallengeSender: NSObject, URLAuthenticationChallengeSender {
    func use(_: URLCredential, for _: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for _: URLAuthenticationChallenge) {}
    func cancel(_: URLAuthenticationChallenge) {}
}
