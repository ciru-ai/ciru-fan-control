import Foundation
import XCTest

final class WatchdogSignatureTests: XCTestCase {
    private func run(_ program: URL, _ arguments: [String]) throws -> Int32 {
        let child = Process()
        child.executableURL = program
        child.arguments = arguments
        try child.run()
        child.waitUntilExit()
        return child.terminationStatus
    }

    func testAdHocSnapshotMustMatchTheRunningCLI() throws {
        let files = FileManager.default
        let temporary = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: temporary) }

        // Build a tiny independent process around the shipped verifier so it
        // compares its candidate against the kernel's own running code identity.
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let service = project.appendingPathComponent("Sources/FanService")
        let main = temporary.appendingPathComponent("main.swift")
        let probe = temporary.appendingPathComponent("probe")
        let copy = temporary.appendingPathComponent("copy")
        let substitute = temporary.appendingPathComponent("substitute")
        let source = """
        import Foundation
        do { try WatchdogExecutable.verify(URL(fileURLWithPath: CommandLine.arguments[1])) }
        catch { exit(1) }
        """
        try source.write(to: main, atomically: true, encoding: .utf8)
        XCTAssertEqual(try run(URL(fileURLWithPath: "/usr/bin/xcrun"), [
            "swiftc", main.path, service.appendingPathComponent("WatchdogExecutable.swift").path,
            service.appendingPathComponent("Ownership.swift").path, "-o", probe.path
        ]), 0)
        let codesign = URL(fileURLWithPath: "/usr/bin/codesign")
        let sign = ["--force", "--sign", "-", "--options", "runtime", "--identifier", "ai.ciru.fancontrol.cli"]
        XCTAssertEqual(try run(codesign, sign + [probe.path]), 0)
        try files.copyItem(at: probe, to: copy)
        XCTAssertEqual(try run(probe, [copy.path]), 0)

        try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: substitute)
        XCTAssertEqual(try run(codesign, sign + [substitute.path]), 0)
        XCTAssertEqual(try run(probe, [substitute.path]), 1)
    }
}
