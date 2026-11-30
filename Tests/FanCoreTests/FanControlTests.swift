import CSMC
import FanWire
import XCTest
@testable import FanCore

private final class Fixture: FanIO {
    var values: [String: Double] = [
        "FNum": 2, "F0Ac": 1010, "F1Ac": 1020, "F0Tg": 1000, "F1Tg": 1000,
        "F0Mn": 1000, "F1Mn": 1000, "F0Mx": 3625, "F1Mx": 3625, "F0md": 0, "F1md": 0,
        "TaRR": 34, "TaFL": 29, "TaFR": 30, "TaRL": 31, "Tg02": 37, "Tg4f": 38,
        "TCMb": 45, "PD0R": 15
    ]
    var writes = [(String, Double)]()
    var failManual: String?
    var failAuto: String?
    var ignored: String?

    func read(_ key: String) -> Double? { values[key] }
    func write(_ key: String, _ value: Double) -> Bool {
        writes.append((key, value))
        if value == 0 ? key == failAuto : key == failManual { return false }
        if key != ignored { values[key] = value }
        return true
    }

    func controller(model: String = "Mac17,15", chip: String = "Apple M5 Ultra",
                    product: String = "Mac Studio (M5 Ultra)") -> FanController {
        FanController(io: self, model: model, chip: chip, product: product)
    }
}

final class FanControlTests: XCTestCase {
    func testStatusAndAutoTicksAreReadOnlyAndReportReferenceTarget() {
        let fixture = Fixture(), controller = fixture.controller()
        controller.tick()
        let status = controller.status()
        XCTAssertTrue(status.supported)
        XCTAssertEqual(status.target, 1600)
        XCTAssertEqual(status.gpu, 38)
        XCTAssertEqual(status.intake, 31)
        XCTAssertEqual(status.fan1, 1020)
        XCTAssertEqual(status.preset, .auto)
        XCTAssertTrue(fixture.writes.isEmpty)
    }

    func testReferenceBreakpointsAndHalfUpRounding() {
        let fixtures: [(String, Double, Double)] = [
            ("TaRR", 46, 1900), ("TaRR", 60, 2500),
            ("TaFL", 41, 2250), ("TaFR", 46, 3200),
            ("Tg02", 47, 1950), ("Tg4f", 52, 2600), ("Tg02", 59, 3125),
            ("Tg02", 66, 3625), ("TCMb", 62, 2625), ("TCMb", 70, 3625),
            ("PD0R", 35, 1600), ("PD0R", 35.01, 2200), ("PD0R", 75, 2925),
            ("PD0R", 115, 3625), ("TaRR", 43.125, 1625),
            // Float inputs immediately below a half-step in the arm64 C implementation.
            ("PD0R", 58.1578865, 2600), ("PD0R", 63.7719231, 2700)
        ]
        for (key, value, expected) in fixtures {
            let io = Fixture()
            io.values[key] = value
            XCTAssertEqual(io.controller().status().target, expected, "\(key) = \(value)")
        }
    }

    func testBurstHoldsTwentyLowSamplesThenDropsOneHundredPerTick() throws {
        let io = Fixture(), controller = io.controller()
        try controller.select(.sustained, curve: .init())
        io.values["PD0R"] = 120
        controller.tick()
        XCTAssertEqual(io.values["F1Tg"], 3625)
        io.values["PD0R"] = 15
        for _ in 0..<20 {
            controller.tick()
            XCTAssertEqual(io.values["F0Tg"], 3625)
        }
        controller.tick()
        XCTAssertEqual(io.values["F0Tg"], 3525)
        controller.tick()
        XCTAssertEqual(io.values["F1Tg"], 3425)
    }

    func testRepeatedSelectionDoesNotConsumeOneSecondRampOrHoldTicks() throws {
        let io = Fixture(), controller = io.controller()
        try controller.select(.sustained, curve: .init())
        io.values["PD0R"] = 120
        controller.tick()
        io.values["PD0R"] = 15
        let previousWrites = io.writes.count
        for _ in 0..<25 { try controller.select(.sustained, curve: .init()) }
        XCTAssertEqual(io.writes.count, previousWrites)
        XCTAssertEqual(io.values["F1Tg"], 3625)
    }

    func testFirstHighSampleAloneDoesNotArmReferenceHold() throws {
        let io = Fixture(), controller = io.controller()
        io.values["PD0R"] = 115
        try controller.select(.sustained, curve: .init())
        io.values["PD0R"] = 15
        controller.tick()
        XCTAssertEqual(io.values["F0Tg"], 3525)
    }

    func testNonStudioOrWrongChipOrFanCountCanNeverWrite() {
        for (model, chip, product, count) in [
            ("Mac17,15", "Apple M4 Ultra", "Mac Studio", 2),
            ("MacX,Y", "Apple M5 Max", "MacBook Pro", 2),
            ("MacX,Y", "Apple M5 Max", "", 2),
            ("Mac17,15", "Apple M5 Ultra", "Mac Studio", 1)
        ] {
            let io = Fixture()
            io.values["FNum"] = Double(count)
            let controller = io.controller(model: model, chip: chip, product: product)
            XCTAssertFalse(controller.status().supported)
            XCTAssertThrowsError(try controller.select(.max, curve: .init()))
            XCTAssertThrowsError(try controller.restore())
            XCTAssertTrue(io.writes.isEmpty)
        }
    }

    func testMaxStudioCanSkipUnavailableGPUSensorAndUsesSharedFanRange() throws {
        let io = Fixture()
        io.values.removeValue(forKey: "Tg02")
        io.values["F1Mx"] = 3400
        let controller = io.controller(model: "MacX,Y", chip: "Apple M5 Max", product: "Mac Studio (M5 Max)")
        try controller.select(.max, curve: .init())
        XCTAssertEqual(io.values["F0Tg"], 3400)
        XCTAssertEqual(io.values["F1Tg"], 3400)
        XCTAssertEqual(io.values["F0md"], 1)
    }

    func testBadThermalGroupsFanFeedbackOrLimitsBlockManualAcquisition() {
        for keys in [["Tg02", "Tg4f"], ["TaFL", "TaFR", "TaRL"], ["TaRR"], ["PD0R"],
                     ["TCMb"], ["F1Ac"], ["F0Tg"], ["F1md"], ["F1Mx"], ["F0Mn"]] {
            let io = Fixture()
            keys.forEach { io.values[$0] = .nan }
            let controller = io.controller()
            XCTAssertFalse(controller.status().supported, keys.description)
            XCTAssertThrowsError(try controller.select(.max, curve: .init()))
            XCTAssertTrue(io.writes.isEmpty)
        }
    }

    func testImpossibleFeedbackWithinNumericRangeStillBlocksControl() {
        for (key, value) in [("F0Ac", 20_000.0), ("F1Tg", 5000.0), ("F0md", 2.0)] {
            let io = Fixture()
            io.values[key] = value
            XCTAssertThrowsError(try io.controller().select(.max, curve: .init()), key)
            XCTAssertTrue(io.writes.isEmpty, key)
        }
    }

    func testCustomSelectionUsesBothEditableEndpointsAndValidatesBeforeWriting() throws {
        let io = Fixture(), controller = io.controller()
        let curve = CustomCurve(coolC: 40, hotC: 60, coolRPM: 1800, hotRPM: 3450)
        io.values["Tg02"] = 50
        try controller.select(.custom, curve: curve)
        XCTAssertEqual(controller.status().command, 2625)
        XCTAssertEqual(controller.status().driver, "Custom GPU")
        let before = io.writes.count
        XCTAssertThrowsError(try controller.select(.custom, curve: CustomCurve(coolC: 65, hotC: 50)))
        XCTAssertEqual(io.writes.count, before)
        XCTAssertEqual(controller.status().command, 2625)
    }

    func testDistinctThermalDriversAreReportedInAuto() {
        for (key, value, driver) in [("PD0R", 115.0, "System power"), ("TaRR", 52.0, "Rear TB5"),
                                     ("TCMb", 70.0, "SoC die"), ("TaRL", 46.0, "Intake"),
                                     ("Tg31", 66.0, "GPU die")] {
            let io = Fixture()
            io.values[key] = value
            XCTAssertEqual(io.controller().status().driver, driver)
        }
    }

    func testInvalidStreakResetsAfterGoodSampleAndFifthInvalidRestoresBothFans() throws {
        let io = Fixture(), controller = io.controller()
        try controller.select(.sustained, curve: .init())
        io.values["F0Mx"] = 1500
        for _ in 0..<4 { controller.tick() }
        XCTAssertEqual(io.values["F0md"], 1)
        io.values["F0Mx"] = 3625
        controller.tick()
        io.values.removeValue(forKey: "TCMb")
        for _ in 0..<4 { controller.tick() }
        XCTAssertEqual(io.values["F1md"], 1)
        controller.tick()
        XCTAssertEqual(io.values["F0md"], 0)
        XCTAssertEqual(io.values["F1md"], 0)
        XCTAssertEqual(controller.status().preset, .auto)
    }

    func testAnyManualWriteFailureOrIncorrectReadbackRestoresBothFans() {
        for key in ["F0md", "F1md", "F0Tg", "F1Tg"] {
            for drop in [false, true] {
                let io = Fixture(), controller = io.controller()
                if drop { io.ignored = key } else { io.failManual = key }
                XCTAssertThrowsError(try controller.select(.max, curve: .init()))
                XCTAssertEqual(io.values["F0md"], 0)
                XCTAssertEqual(io.values["F1md"], 0)
                XCTAssertTrue(io.writes.contains { $0 == ("F1md", 0) })
            }
        }
    }

    func testRestorationTriesBothModesAndRetriesUnverifiedRecovery() throws {
        let io = Fixture(), controller = io.controller()
        try controller.select(.sustained, curve: .init())
        io.failAuto = "F0md"
        XCTAssertThrowsError(try controller.restore())
        XCTAssertEqual(io.values["F0md"], 1)
        XCTAssertEqual(io.values["F1md"], 0)
        io.failAuto = nil
        controller.tick()
        XCTAssertEqual(io.values["F0md"], 0)
        XCTAssertEqual(io.values["F1md"], 0)
        let count = io.writes.count
        controller.tick()
        XCTAssertEqual(count, io.writes.count)
    }

    func testFreshRecoveryCanReturnToAutoWithMissingThermalSensors() throws {
        let io = Fixture()
        io.values["F0md"] = 1
        io.values["F1md"] = 1
        io.values.removeValue(forKey: "TCMb")
        let controller = io.controller()
        try controller.restore()
        XCTAssertEqual(io.values["F0md"], 0)
        XCTAssertEqual(io.values["F1md"], 0)
    }

    func testBalancedAndCustomHaveAdjustableIdleAndHardThermalFloor() throws {
        for preset in [Preset.balanced, .custom] {
            let io = Fixture(), controller = io.controller()
            let curve = CustomCurve(coolC: 45, hotC: 85, coolRPM: 1100, hotRPM: 1150)
            try controller.select(preset, curve: curve)
            XCTAssertLessThan(try XCTUnwrap(controller.status().command), 1600)
            io.values["Tg02"] = 66
            controller.tick()
            XCTAssertEqual(io.values["F1Tg"], 3625)
            io.values["Tg02"] = 38
            io.values["TaRR"] = 52
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(controller.status().target), 2500)
            io.values["TaRR"] = 34
            io.values["TCMb"] = 70
            XCTAssertEqual(controller.status().target, 3625)
        }
    }

    func testSMCDecodesOnlyKnownExactSizeFiniteValues() {
        func decoded(_ type: UInt32, _ bytes: [UInt8]) -> Float? {
            var output: Float = 0
            return bytes.withUnsafeBufferPointer {
                ciru_smc_decode(type, $0.baseAddress, $0.count, &output) ? output : nil
            }
        }
        XCTAssertEqual(decoded(0x666c7420, [0, 0, 0x84, 0x42]), 66)
        XCTAssertEqual(decoded(0x73703738, [0xfe, 0x80]), -1.5)
        XCTAssertEqual(decoded(0x75693820, [2]), 2)
        XCTAssertNil(decoded(0x666c7420, [0, 0, 0xc0, 0x7f]))
        XCTAssertNil(decoded(0x666c7420, [1]))
        XCTAssertNil(decoded(0, [1]))
    }
}
