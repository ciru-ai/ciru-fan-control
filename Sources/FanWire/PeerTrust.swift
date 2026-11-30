import CryptoKit
import Foundation
import Security

public enum PeerTrust {
    private static let allowed = ["ai.ciru.fancontrol", "ai.ciru.fancontrol.cli"]

    /// Bind IPC to the leaf certificate of the running signed process. Both programs
    /// ship in the same release. No filesystem path, client PID or bundle metadata
    /// supplied by the peer is used as proof of identity.
    public static func requirement(for ids: [String]) throws -> String {
        guard !ids.isEmpty, ids.allSatisfy(allowed.contains) else {
            throw TrustError("Unknown peer identifier.")
        }
        var code: SecCode?
        var signature: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &signature) == errSecSuccess, let signature,
              SecCodeCopySigningInformation(signature, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let details = info as? [String: Any],
              let chain = details[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = chain.first else {
            throw TrustError("Fan control requires an app and helper signed with a code-signing certificate.")
        }
        let certificate = SecCertificateCopyData(leaf) as Data
        let fingerprint = Insecure.SHA1.hash(data: certificate).map { String(format: "%02x", $0) }.joined()
        let signer = "certificate leaf = H\"\(fingerprint)\""
        var ownRequirement: SecRequirement?
        guard SecRequirementCreateWithString(signer as CFString, [], &ownRequirement) == errSecSuccess,
              SecCodeCheckValidity(code, [], ownRequirement) == errSecSuccess else {
            throw TrustError("The running signature could not be verified.")
        }
        let identifiers = ids.map { "identifier \"\($0)\"" }.joined(separator: " or ")
        return "(\(identifiers)) and \(signer)"
    }

    private struct TrustError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
