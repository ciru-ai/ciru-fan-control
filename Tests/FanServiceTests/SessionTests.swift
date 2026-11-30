import Darwin
import Foundation
import FanWire
import XCTest
@testable import FanService

private final class SimulatedFans: ServiceFans {
    var targetsStudioHardware = true
    var sample = Status()
    var writes: [String] = []
    var failRestore = false

    init() {
        sample.supported = true
        sample.fan0Mode = 0
        sample.fan1Mode = 0
    }
    func status() -> Status { sample }
    func select(_ preset: Preset, curve: CustomCurve) throws {
        writes.append(preset.rawValue)
        sample.preset = preset
        sample.fan0Mode = 1
        sample.fan1Mode = 1
        sample.curve = curve
    }
    func tick() { writes.append("tick") }
    func restore() throws {
        writes.append("restore")
        if failRestore { throw ServiceError("Restore failed") }
        sample.preset = .auto
        sample.fan0Mode = 0
        sample.fan1Mode = 0
    }
}

private final class ServiceFixture {
    let fans = SimulatedFans()
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    let watchdog = SimulatedWatchdog()
    var watchdogStarts = 0
    var externalOwner = false
    lazy var session = Session(controller: fans, createLock: { [unowned self] in
        try WriterLock(path: self.path, owner: getuid())
    }, checkOwnership: { [unowned self] in
        if self.externalOwner { throw PassiveOwner("Legacy daemon active") }
    }, createWatchdog: { [unowned self] _ in
        self.watchdogStarts += 1
        return self.watchdog
    })
    deinit { unlink(path) }
}

private final class SimulatedWatchdog: RecoveryMonitor {
    var alive = true
    func check() throws {
        if !alive { throw ServiceError("Recovery process lost") }
    }
}

final class SessionTests: XCTestCase {
    func testTerminationInterruptAndHangupEachRestoreBothSimulatedFans() throws {
        let f = ServiceFixture()
        f.session.enablePowerMonitoring()
        let completed = DispatchSemaphore(value: 0)
        let numbers = [SIGTERM, SIGINT, SIGHUP]
        let previous = numbers.map { number -> sigaction in
            var action = sigaction()
            sigaction(number, nil, &action)
            return action
        }
        let sources = terminationSignals(queue: DispatchQueue(label: "test.signals")) {
            do { try f.session.shutdown() }
            catch { XCTFail(error.localizedDescription) }
            completed.signal()
        }
        defer {
            sources.forEach { $0.cancel() }
            for (number, var action) in zip(numbers, previous) { sigaction(number, &action, nil) }
        }
        for number in numbers {
            try f.session.select(.max, curve: nil, client: nil)
            XCTAssertEqual(kill(getpid(), number), 0)
            XCTAssertEqual(completed.wait(timeout: .now() + 3), .success)
            XCTAssertEqual(f.fans.sample.fan0Mode, 0)
            XCTAssertEqual(f.fans.sample.fan1Mode, 0)
        }
        XCTAssertEqual(f.fans.writes, ["max", "restore", "max", "restore", "max", "restore"])
    }

    func testSleepRestoresThenWakeReappliesOnlyTheCurrentLease() throws {
        let f = ServiceFixture()
        let client = UUID()
        f.session.enablePowerMonitoring()
        try f.session.select(.max, curve: nil, client: client)
        f.session.sleep()
        f.session.tick()
        f.session.wake()
        f.session.sleep()
        try f.session.release(client: client)
        f.session.wake()
        XCTAssertEqual(f.fans.writes, ["max", "restore", "max", "restore"])
    }

    func testLosingOwnershipSuppressesTickSignalAndExplicitAutoWrites() throws {
        let f = ServiceFixture()
        f.session.enablePowerMonitoring()
        try f.session.select(.sustained, curve: nil, client: nil)
        f.externalOwner = true
        f.session.tick()
        XCTAssertThrowsError(try f.session.shutdown())
        XCTAssertThrowsError(try f.session.select(.auto, curve: nil, client: nil))
        XCTAssertFalse(f.session.status().supported)
        XCTAssertEqual(f.fans.writes, ["sustained"])
        f.externalOwner = false
        f.session.tick()
        XCTAssertEqual(f.fans.writes, ["sustained", "restore"])
    }

    func testPassiveUninstallWithLegacyControllerPerformsNoWrites() throws {
        let f = ServiceFixture()
        f.externalOwner = true
        try f.session.select(.auto, curve: nil, client: nil)
        XCTAssertEqual(f.session.status().message, "Legacy daemon active")
        XCTAssertTrue(f.fans.writes.isEmpty)
    }

    func testAutoRestoresManuallyEngagedFansEvenWithMissingTelemetry() throws {
        let f = ServiceFixture()
        f.fans.sample.supported = false
        f.fans.sample.fan1Mode = 1
        try f.session.select(.auto, curve: nil, client: nil)
        XCTAssertEqual(f.fans.writes, ["restore"])
    }

    func testKnownStudioWithUnreadableModesCannotAcknowledgeAnUnconfirmedRestore() throws {
        let f = ServiceFixture()
        f.fans.sample.supported = false
        f.fans.sample.fan0Mode = nil
        f.fans.sample.fan1Mode = nil
        f.fans.failRestore = true
        XCTAssertThrowsError(try f.session.select(.auto, curve: nil, client: nil))
        XCTAssertEqual(f.fans.writes, ["restore"])
    }

    func testUnsupportedMacAcknowledgesPassiveRemovalWithoutWrites() throws {
        let f = ServiceFixture()
        f.fans.targetsStudioHardware = false
        f.fans.sample.supported = false
        f.fans.sample.fan0Mode = nil
        f.fans.sample.fan1Mode = nil
        try f.session.select(.auto, curve: nil, client: nil)
        XCTAssertTrue(f.fans.writes.isEmpty)
    }

    func testLostWatchdogDisengagesBeforeAnyFurtherManualWrite() throws {
        let f = ServiceFixture()
        f.session.enablePowerMonitoring()
        try f.session.select(.max, curve: nil, client: nil)
        f.watchdog.alive = false
        f.session.tick()
        XCTAssertEqual(f.fans.writes, ["max", "restore"])
        XCTAssertEqual(f.watchdogStarts, 1)
    }

    func testFailedShutdownLeavesRecoveryPendingAndAutomaticRetry() throws {
        let f = ServiceFixture()
        f.session.enablePowerMonitoring()
        try f.session.select(.max, curve: nil, client: nil)
        f.fans.failRestore = true
        XCTAssertThrowsError(try f.session.shutdown())
        f.session.tick()
        f.fans.failRestore = false
        f.session.tick()
        f.session.tick()
        XCTAssertEqual(f.fans.writes, ["max", "restore", "restore", "restore"])
    }
}
