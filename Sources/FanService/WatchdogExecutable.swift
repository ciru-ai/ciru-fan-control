import Darwin
import FanWire
import Foundation
import Security

/// The app bundle can be updated or moved while the root helper is running.
/// Execute only a verified copy inside a fresh root-private directory.
final class WatchdogExecutable {
    let url: URL
    private let directory: URL

    init() throws {
        var template = Array("/private/var/run/ai.ciru.fancontrol.XXXXXXXX".utf8CString)
        guard mkdtemp(&template) != nil else { throw ServiceError("Cannot create a private recovery directory.") }
        directory = URL(fileURLWithPath: String(cString: template), isDirectory: true)
        url = directory.appendingPathComponent("ciru-fan-ctrl")
        do {
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(getpid(), &path, UInt32(path.count)) > 0 else {
                throw ServiceError("Cannot locate the running controller.")
            }
            try Self.copy(from: String(cString: path), to: url.path)
            try Self.verify(url)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    private static func copy(from source: String, to target: String) throws {
        let input = open(source, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw ServiceError("Cannot read the controller executable.") }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw ServiceError("Invalid controller executable.")
        }
        let output = open(target, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o500)
        guard output >= 0 else { throw ServiceError("Cannot create the recovery executable.") }
        defer { close(output) }
        guard fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
            throw ServiceError("Cannot copy the recovery executable.")
        }
    }

    static func verify(_ url: URL) throws {
        let signer = try PeerTrust.requirement(for: ["ai.ciru.fancontrol.cli"])
        var expected: SecRequirement?
        var copy: SecStaticCode?
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate)
        guard SecRequirementCreateWithString(signer as CFString, [], &expected) == errSecSuccess,
              let expected,
              SecStaticCodeCreateWithPath(url as CFURL, [], &copy) == errSecSuccess, let copy,
              SecStaticCodeCheckValidity(copy, strict, expected) == errSecSuccess else {
            throw ServiceError("Recovery executable signature verification failed.")
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(copy, [], &info) == errSecSuccess,
              let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data,
              !hash.isEmpty else { throw ServiceError("Cannot identify the recovery executable.") }
        let hex = hash.map { String(format: "%02x", $0) }.joined()
        let match = "cdhash H\"\(hex)\""
        var digest: SecRequirement?
        var running: SecCode?
        guard SecRequirementCreateWithString(match as CFString, [], &digest) == errSecSuccess, let digest,
              SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCheckValidity(running, [], digest) == errSecSuccess else {
            throw ServiceError("Recovery executable differs from the running controller.")
        }
    }
}
