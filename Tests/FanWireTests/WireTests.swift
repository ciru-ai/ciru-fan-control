import Foundation
import XCTest
@testable import FanWire

final class WireTests: XCTestCase {
    func testCustomCurveRequiresFiniteAscendingThermalAnchors() {
        XCTAssertTrue(CustomCurve().isValid)
        for bad in [
            CustomCurve(coolC: 66, hotC: 42), CustomCurve(coolC: .nan),
            CustomCurve(hotRPM: .infinity), CustomCurve(coolRPM: 3200, hotRPM: 1200),
            CustomCurve(coolRPM: -50)
        ] { XCTAssertFalse(bad.isValid) }
    }

    func testMalformedActionOrPresetIsRejectedByWireDecoder() {
        for json in [#"{"action":"write"}"#, #"{"action":"select","preset":"arbitrary"}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(FanRequest.self, from: Data(json.utf8)))
        }
    }

    func testReadingsDifferentiateZeroFromMissing() throws {
        var sample = Status()
        sample.watts = 0
        let reply = try JSONDecoder().decode(FanReply.self, from: JSONEncoder().encode(FanReply(status: sample)))
        XCTAssertEqual(reply.status?.watts, 0)
        XCTAssertNil(reply.status?.gpu)
    }

    func testUnrecognizedPeerIdentifiersAreRejected() {
        XCTAssertThrowsError(try PeerTrust.requirement(for: []))
        XCTAssertThrowsError(try PeerTrust.requirement(for: ["unrecognized.identifier"]))
    }
}
