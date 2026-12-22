import Foundation
import Security

enum SignatureCheck {
    static let running = "SecCodeCheckValidity"
    static let apple = "SecCodeCheckValidity(anchor apple)"
    static let appleIssued = "SecCodeCheckValidity(anchor apple generic)"
    static let team = "SecCodeCheckValidity(certificate names the team)"
    static let information = "SecCodeCopySigningInformation"
}

extension DarwinSystemSource {

    static let signatureKeys: Set<String> = [
        kSecCodeInfoIdentifier as String, kSecCodeInfoTeamIdentifier as String, kSecCodeInfoFlags as String,
    ]

    static func requirement(namingTeam team: String) -> String? {
        guard !team.isEmpty, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        let signedByTheAppStore = "certificate leaf[field.1.2.840.113635.100.6.1.9] exists"
        return "anchor apple generic and (\(signedByTheAppStore) or certificate leaf[subject.OU] = \"\(team)\")"
    }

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
        func validity(requiring text: String?) throws -> Value {
            var requirement: SecRequirement?
            if let text {
                try require(
                    SecRequirementCreateWithString(text as CFString, [], &requirement), "SecRequirementCreateWithString")
            }
            return .int(Int(SecCodeCheckValidity(running, .noNetworkAccess, requirement)))
        }
        var checks: Record = [SignatureCheck.running: try validity(requiring: nil)]

        var stored: SecStaticCode?
        try require(SecCodeCopyStaticCode(running, [], &stored), "SecCodeCopyStaticCode")
        guard let stored else { throw SystemSourceError.unexpectedShape(function: "SecCodeCopyStaticCode") }
        var information: CFDictionary?
        try require(
            SecCodeCopySigningInformation(stored, SecCSFlags(rawValue: kSecCSSigningInformation), &information),
            "SecCodeCopySigningInformation")
        let identity = NativeFields.record(
            coreFoundation: information, excluding: { !Self.signatureKeys.contains($0) })
        checks[SignatureCheck.information] = .object(identity)
        guard checks[SignatureCheck.running] == 0 else { return checks }

        checks[SignatureCheck.apple] = try validity(requiring: "anchor apple")
        checks[SignatureCheck.appleIssued] = try validity(requiring: "anchor apple generic")
        if let team = identity[kSecCodeInfoTeamIdentifier as String]?.stringValue {
            checks[SignatureCheck.team] =
                try Self.requirement(namingTeam: team).map(validity) ?? .int(Int(errSecCSReqFailed))
        }
        return checks
    }
}
