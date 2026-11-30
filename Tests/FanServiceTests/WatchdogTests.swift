import Darwin
import Foundation
import XCTest
@testable import FanService

final class WatchdogTests: XCTestCase {
    func testOwnershipProbeFailureKeepsMarkerUntilNextSuccessfulProbe() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { unlink(path) }
        let lock = try WriterLock(path: path, owner: getuid())
        try lock.markDirty()
        var pair = [Int32](repeating: -1, count: 2)
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        close(pair[0])
        defer { close(pair[1]) }
        var probes = 0
        var writes = 0
        try recoverAfterControllerExit(channel: pair[1], lockFD: lock.fd, checkOwnership: {
            probes += 1
            XCTAssertTrue(try WriterLock.needsRecovery(fd: lock.fd))
            if probes == 1 { throw ServiceError("Ownership probe unavailable") }
        }, restore: {
            XCTAssertEqual(probes, 2)
            writes += 1
        })
        XCTAssertEqual(writes, 1)
        XCTAssertFalse(try WriterLock.needsRecovery(fd: lock.fd))
    }

    func testSimulatedControllerSIGKILLWakesIndependentRecoveryAndClearsMarker() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { unlink(path) }
        let lock = try WriterLock(path: path, owner: getuid())
        try lock.markDirty()
        var pair = [Int32](repeating: -1, count: 2)
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        let monitored = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
        let recovery = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        XCTAssertEqual(fcntl(recovery.fileDescriptor, F_SETFD, FD_CLOEXEC), 0)

        // A disposable child owns the controller end of the channel. Its abrupt
        // death closes the last reference, just as it does in the root service.
        let victim = Process()
        victim.executableURL = URL(fileURLWithPath: "/bin/sleep")
        victim.arguments = ["10"]
        victim.standardInput = monitored
        try victim.run()
        defer { if victim.isRunning { victim.terminate(); victim.waitUntilExit() } }
        let restored = expectation(description: "Crash recovery attempted")
        let finished = expectation(description: "Recovery completed")
        DispatchQueue.global().async {
            do {
                try recoverAfterControllerExit(channel: recovery.fileDescriptor, lockFD: lock.fd,
                                               checkOwnership: {}, restore: { restored.fulfill() })
            } catch { XCTFail(error.localizedDescription) }
            finished.fulfill()
        }
        var ready: UInt8 = 0
        var event = pollfd(fd: monitored.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&event, 1, 3000) > 0 else { return XCTFail("No watchdog handshake") }
        XCTAssertEqual(read(monitored.fileDescriptor, &ready, 1), 1)
        XCTAssertEqual(ready, 1)
        XCTAssertTrue(try WriterLock.needsRecovery(fd: lock.fd))
        try monitored.close()
        XCTAssertEqual(kill(victim.processIdentifier, SIGKILL), 0)
        victim.waitUntilExit()
        wait(for: [restored, finished], timeout: 3)
        XCTAssertFalse(try WriterLock.needsRecovery(fd: lock.fd))
    }
}
