import Foundation
import SystemConfiguration

enum NetworkStoreKey {
    static let globalIPv4 = "State:/Network/Global/IPv4"
    static let globalIPv6 = "State:/Network/Global/IPv6"
    static let globalDNS = "State:/Network/Global/DNS"
    static let globals = [globalIPv4, globalIPv6, globalDNS]

    static func setup(ofService service: String) -> String { "Setup:/Network/Service/\(service)" }

    static func service(ofDNSKey key: String) -> String? {
        let parts = key.split(separator: "/")
        guard parts.count == 5, key.hasPrefix("State:/Network/Service/"), parts[4] == "DNS" else { return nil }
        return String(parts[3])
    }
}

extension ToolCatalog {

    public static let networkConfigurationName = "system_get_network_configuration"

    static let networkConfiguration = SystemTool(
        Tool(
            name: networkConfigurationName,
            title: "DNS, router and proxies",
            description: "Reads the network configuration in use: primary interface, router, DNS servers and proxies.",
            inputSchema: Schema.object(properties: [:]),
            annotations: .readOnly, effect: .read, on: "network configuration")
    ) { tools, reading, _ in try tools.networkConfiguration(reading) }
}

extension SystemTools {

    private static let withheldProxyKeys: Set<String> = [
        kSCPropNetProxiesHTTPUser as String, kSCPropNetProxiesHTTPSUser as String,
        kSCPropNetProxiesFTPUser as String, kSCPropNetProxiesRTSPUser as String,
        kSCPropNetProxiesSOCKSUser as String, kSCPropNetProxiesGopherUser as String,
        kSCPropNetProxiesProxyAutoConfigJavaScript as String,
    ]
    private static let configurationURLKey = kSCPropNetProxiesProxyAutoConfigURLString as String

    func networkConfiguration(_ reading: Record) throws -> SystemReply {
        let configuration = try source.networkConfiguration()
        let store = Self.entriesInUse(of: configuration.store)
        var withheld: Set<String> = []
        let proxies = Self.withoutSecrets(configuration.proxies, withheld: &withheld)

        let routes = [NetworkStoreKey.globalIPv4, NetworkStoreKey.globalIPv6].compactMap { store[$0] }
        var notices: [String] = []
        if routes.isEmpty {
            notices.append("macOS publishes no primary network interface or router: no network service is in use.")
        }
        if store[NetworkStoreKey.globalDNS] == nil { notices.append("macOS publishes no DNS servers in use.") }
        if !withheld.isEmpty {
            notices.append("Not shown, because it can hold secrets: \(withheld.sorted().joined(separator: ", ")).")
        }

        let whole = Value.object([
            "SCDynamicStoreCopyMultiple": .object(store.mapValues(Value.object)),
            "SCDynamicStoreCopyProxies": proxies,
        ])
        let text = ToolStandard.fitting(max(Self.longestList(in: whole), 1)) { size in
            var shortened: [String] = []
            let fitted = Self.shortened(whole, to: size, field: "", notices: &shortened)
            return ToolStandard.withNotices(
                notices + shortened.sorted(), render(reading, fitted.objectValue ?? [:]))
        }
        let interfaces = Set(routes.compactMap { $0[kSCDynamicStorePropNetPrimaryInterface as String]?.stringValue })
        return SystemReply(text, objects: interfaces.sorted().map { TouchedObject(name: $0) })
    }

    private static func entriesInUse(of store: [String: Record]) -> [String: Record] {
        func named(_ entry: Record, service: String?) -> Record {
            guard let service,
                let name = store[NetworkStoreKey.setup(ofService: service)]?[kSCPropUserDefinedName as String]
            else { return entry }
            return entry.merging([Field.serviceName: name]) { current, _ in current }
        }
        var entries: [String: Record] = [:]
        for (key, entry) in store {
            if NetworkStoreKey.globals.contains(key) {
                entries[key] = named(
                    entry, service: entry[kSCDynamicStorePropNetPrimaryService as String]?.stringValue)
            } else if let service = NetworkStoreKey.service(ofDNSKey: key),
                entry[kSCPropNetDNSSupplementalMatchDomains as String] != nil
            {
                entries[key] = named(entry, service: service)
            }
        }
        return entries
    }

    private static func withoutSecrets(_ value: Value, withheld: inout Set<String>) -> Value {
        switch value {
        case .object(let fields):
            var kept: Record = [:]
            for (field, entry) in fields {
                if withheldProxyKeys.contains(field) {
                    withheld.insert(field)
                } else if field == configurationURLKey, let address = entry.stringValue {
                    let shown = withoutCredentials(address)
                    if shown != address {
                        withheld.insert(shown == nil ? field : "the user, password, query and fragment of \(field)")
                    }
                    kept[field] = shown.map(Value.string)
                } else {
                    kept[field] = withoutSecrets(entry, withheld: &withheld)
                }
            }
            return .object(kept)
        case .array(let entries):
            return .array(entries.map { withoutSecrets($0, withheld: &withheld) })
        default:
            return value
        }
    }

    private static func withoutCredentials(_ address: String) -> String? {
        guard var parts = URLComponents(string: address, encodingInvalidCharacters: false) else { return nil }
        if parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil { return address }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        return parts.string
    }

    private static func longestList(in value: Value) -> Int {
        switch value {
        case .object(let fields): return fields.values.map(longestList).max() ?? 0
        case .array(let entries): return max(entries.count, entries.map(longestList).max() ?? 0)
        default: return 0
        }
    }

    private static func shortened(
        _ value: Value, to size: Int, field: String, notices: inout [String]
    ) -> Value {
        switch value {
        case .object(let fields):
            var kept: Record = [:]
            for (name, entry) in fields { kept[name] = shortened(entry, to: size, field: name, notices: &notices) }
            return .object(kept)
        case .array(let entries) where entries.count > size:
            notices.append(
                "Showing the first \(size) of the \(entries.count) entries of \(field); the rest do not fit in a result.")
            return .array(Array(entries.prefix(size)))
        default:
            return value
        }
    }
}
