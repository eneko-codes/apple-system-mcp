import Foundation
import Security

extension DarwinSystemSource {

    static let signatureKeys: Set<String> = [
        kSecCodeInfoIdentifier as String, kSecCodeInfoTeamIdentifier as String, kSecCodeInfoFlags as String,
        kSecCodeInfoPlatformIdentifier as String,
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
        var stored: SecStaticCode?
        try require(SecCodeCopyStaticCode(running, [], &stored), "SecCodeCopyStaticCode")
        guard let stored else { throw SystemSourceError.unexpectedShape(function: "SecCodeCopyStaticCode") }

        let offlineSignatureOnly = SecCSFlags(rawValue: kSecCSBasicValidateOnly).union(.noNetworkAccess)
        let validity = SecStaticCodeCheckValidity(stored, offlineSignatureOnly, nil)

        var information: CFDictionary?
        try require(
            SecCodeCopySigningInformation(stored, SecCSFlags(rawValue: kSecCSSigningInformation), &information),
            "SecCodeCopySigningInformation")
        return [
            "SecStaticCodeCheckValidity": .int(Int(validity)),
            "SecCodeCopySigningInformation": .object(
                NativeFields.record(coreFoundation: information, excluding: { !Self.signatureKeys.contains($0) })),
        ]
    }
}
