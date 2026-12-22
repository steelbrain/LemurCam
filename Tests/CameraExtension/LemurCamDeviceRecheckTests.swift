import CoreMediaIO
@testable import LemurCam
import XCTest

/// Pins what `LemurCamStreamState` does when its device is gone and a device-list change
/// doesn't say whether it came back: it asks for the list again, a few times.
internal final class LemurCamDeviceRecheckTests: XCTestCase {

    private let maxRetries = 3
    private let oldDevice: (deviceID: CMIODeviceID, streamID: CMIOStreamID) = (deviceID: 10, streamID: 11)
    private let newDevice: (deviceID: CMIODeviceID, streamID: CMIOStreamID) = (deviceID: 20, streamID: 21)

    /// The device came back, but the read after that change failed or couldn't tell
    /// which device it is. No other change has to follow, so without another read the
    /// camera stayed dead until LemurCam relaunched.
    func testAReturningDeviceThatIsNotIdentifiedIsLookedForAgain() {
        let state = LemurCamStreamState()
        discoverOldDevice(in: state)
        XCTAssertEqual(state.deviceListChanged(.empty), .deviceLost)

        let unidentified = CMIODeviceList.read(deviceIDs: [newDevice.deviceID], lemurDeviceID: nil)
        XCTAssertEqual(state.deviceListChanged(.unreadable, maxRechecks: 2), .recheck)
        XCTAssertEqual(state.deviceListChanged(unidentified, maxRechecks: 2), .recheck)
        XCTAssertEqual(state.deviceListChanged(unidentified, maxRechecks: 2), .unchanged, "no more rechecks")

        XCTAssertEqual(state.deviceListChanged(.lemur(newDevice.deviceID), maxRechecks: 2), .rediscover)
        XCTAssertEqual(state.prepareRetry(maxRetries: maxRetries), .discover(attempt: 1))
    }

    func testNoRecheckBeforeSetupAskedOrWithoutAnyDevice() {
        let state = LemurCamStreamState()
        XCTAssertEqual(state.deviceListChanged(.unreadable), .unchanged, "setup has not asked for the camera")

        discoverOldDevice(in: state)
        XCTAssertEqual(state.deviceListChanged(.empty), .deviceLost)
        XCTAssertEqual(state.deviceListChanged(.empty), .unchanged, "no device there to identify")
    }

    private func discoverOldDevice(in state: LemurCamStreamState, file: StaticString = #filePath, line: UInt = #line) {
        state.requestDiscovery()
        XCTAssertEqual(state.prepareRetry(maxRetries: maxRetries), .discover(attempt: 1), file: file, line: line)
        XCTAssertEqual(
            state.applyDiscoveryResult(oldDevice), .ready(deviceID: oldDevice.deviceID), file: file, line: line
        )
    }
}
