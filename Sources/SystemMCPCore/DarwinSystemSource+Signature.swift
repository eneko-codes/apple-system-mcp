import Foundation
import Security

enum SignatureCheck {
    static let running = "SecCodeCheckValidity"
    static let apple = "SecCodeCheckValidity(anchor apple)"
    static let appleIssued = "SecCodeCheckValidity(anchor apple generic)"
    static let information = "SecCodeCopySigningInformation"
}

extension DarwinSystemSource {

    static let signatureKeys: Set<String> = [
        kSecCodeInfoIdentifier as String, kSecCodeInfoTeamIdentifier as String, kSecCodeInfoFlags as String,
    ]

    public func signature(pid: Int32) throws -> Record {
        func require(_ status: OSStatus, _ function: String) throws {
            guard status == errSecSuccess else {
                throw SystemSourceError.callFailed(function: function, code: status)
            }
        }
        var running: SecCode?
        try require(
            SecCodeCopyGuestWithAttributes(
                nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &running),
            "SecCodeCopyGuestWithAttributes")
        guard let running else {
            throw SystemSourceError.unexpectedShape(function: "SecCodeCopyGuestWithAttributes")
        }
        var checks: Record = [
            SignatureCheck.running: .int(Int(SecCodeCheckValidity(running, .noNetworkAccess, nil)))
        ]
        if checks[SignatureCheck.running] == 0 {
            for (name, text) in [SignatureCheck.apple: "anchor apple", SignatureCheck.appleIssued: "anchor apple generic"] {
                var requirement: SecRequirement?
                try require(
                    SecRequirementCreateWithString(text as CFString, [], &requirement), "SecRequirementCreateWithString")
                checks[name] = .int(Int(SecCodeCheckValidity(running, .noNetworkAccess, requirement)))
            }
        }

        var stored: SecStaticCode?
        try require(SecCodeCopyStaticCode(running, [], &stored), "SecCodeCopyStaticCode")
        guard let stored else { throw SystemSourceError.unexpectedShape(function: "SecCodeCopyStaticCode") }
        var information: CFDictionary?
        try require(
            SecCodeCopySigningInformation(stored, SecCSFlags(rawValue: kSecCSSigningInformation), &information),
            "SecCodeCopySigningInformation")
        checks[SignatureCheck.information] = .object(
            NativeFields.record(coreFoundation: information, excluding: { !Self.signatureKeys.contains($0) }))
        return checks
    }
}
