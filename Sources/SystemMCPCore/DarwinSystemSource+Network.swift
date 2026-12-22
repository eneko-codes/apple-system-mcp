import Foundation
import SystemConfiguration

extension DarwinSystemSource {

    static let networkGlobalKeys = [kSCEntNetIPv4, kSCEntNetIPv6, kSCEntNetDNS].map {
        SCDynamicStoreKeyCreateNetworkGlobalEntity(nil, kSCDynamicStoreDomainState, $0) as String
    }

    static let networkServicePatterns = [
        SCDynamicStoreKeyCreateNetworkServiceEntity(
            nil, kSCDynamicStoreDomainState, kSCCompAnyRegex, kSCEntNetDNS) as String,
        SCDynamicStoreKeyCreateNetworkServiceEntity(
            nil, kSCDynamicStoreDomainSetup, kSCCompAnyRegex, nil) as String,
    ]

    public func networkConfiguration() throws -> (store: [String: Record], proxies: Value) {
        guard let session = SCDynamicStoreCreate(nil, "apple-system-mcp" as CFString, nil, nil) else {
            throw SystemSourceError.callFailed(function: "SCDynamicStoreCreate", code: SCError())
        }
        guard
            let entries = SCDynamicStoreCopyMultiple(
                session, Self.networkGlobalKeys as CFArray, Self.networkServicePatterns as CFArray)
        else {
            throw SystemSourceError.callFailed(function: "SCDynamicStoreCopyMultiple", code: SCError())
        }
        let proxies = Value.orFailure {
            guard let settings = SCDynamicStoreCopyProxies(session) else {
                let code = SCError()
                if code == kSCStatusOK || code == kSCStatusNoKey { return .object([:]) }
                throw SystemSourceError.callFailed(function: "SCDynamicStoreCopyProxies", code: code)
            }
            return NativeFields.value(coreFoundation: settings)
        }
        return (NativeFields.record(coreFoundation: entries).compactMapValues(\.objectValue), proxies)
    }
}
