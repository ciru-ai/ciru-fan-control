import Darwin
import Foundation
import XCTest
@testable import FanService

final class OwnershipTests: XCTestCase {
    func testMirrorDescriptorKeepsExclusiveLockUntilRecoveryCompletes() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { unlink(path) }
        var writer: WriterLock? = try WriterLock(path: path, owner: getuid())
        try writer!.markDirty()
        let watchdog = dup(writer!.fd)
        XCTAssertGreaterThanOrEqual(watchdog, 0)
        defer { if watchdog >= 0 { close(watchdog) } }
        writer = nil
        XCTAssertThrowsError(try WriterLock(path: path, owner: getuid()))
        XCTAssertTrue(try WriterLock.needsRecovery(fd: watchdog))
    }

    func testInterruptedRestoreLeavesRecoveryPendingForNextLaunch() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { unlink(path) }
        var first: WriterLock? = try WriterLock(path: path, owner: getuid())
        XCTAssertFalse(try WriterLock.needsRecovery(fd: first!.fd))
        try first!.markDirty()
        first = nil
        let next = try WriterLock(path: path, owner: getuid())
        XCTAssertTrue(try WriterLock.needsRecovery(fd: next.fd))
        try WriterLock.markClean(fd: next.fd)
        XCTAssertFalse(try WriterLock.needsRecovery(fd: next.fd))
    }

    func testOldMenuDisconnectCannotCancelNewerOrPersistentSelection() {
        var lease = ControlLease()
        let first = UUID()
        let second = UUID()
        lease.select(client: first)
        lease.select(client: second)
        XCTAssertFalse(lease.release(client: first))
        XCTAssertTrue(lease.release(client: second))
        lease.select(client: first)
        lease.select(client: nil)
        XCTAssertFalse(lease.release(client: first))
    }
}
