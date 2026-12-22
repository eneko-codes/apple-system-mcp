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
    public static let configurationLimitRange = 1...1_000
    public static let defaultConfigurationLimit = 100

    static let networkConfiguration = SystemTool(
        Tool(
            name: networkConfigurationName,
            title: "DNS, router and proxies",
            description: "Reads the network configuration in use: primary interface, router, DNS servers and proxies.",
            inputSchema: Schema.object(properties: [
                "limit": Schema.integer(
                    "Entries of each list to read.", range: configurationLimitRange, default: defaultConfigurationLimit),
                "offset": Schema.integer("Entries of each list to skip.", range: offsetRange, default: 0),
            ]),
            annotations: .readOnly, effect: .read, on: "network configuration")
    ) { try $0.networkConfiguration($1, $2) }
}

extension SystemTools {

    private static let withheldProxyKeys: Set<String> = [
        kSCPropNetProxiesHTTPUser as String, kSCPropNetProxiesHTTPSUser as String,
        kSCPropNetProxiesFTPUser as String, kSCPropNetProxiesRTSPUser as String,
        kSCPropNetProxiesSOCKSUser as String, kSCPropNetProxiesGopherUser as String,
        kSCPropNetProxiesProxyAutoConfigJavaScript as String,
    ]
    private static let configurationURLKey = kSCPropNetProxiesProxyAutoConfigURLString as String

    func networkConfiguration(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let page = try arguments.page(
            defaultLimit: ToolCatalog.defaultConfigurationLimit, limits: ToolCatalog.configurationLimitRange)
        let configuration = try source.networkConfiguration()
        let store = Self.entriesInUse(of: configuration.store)
        var withheld: Set<String> = []
        let proxies = Self.withoutSecrets(configuration.proxies, withheld: &withheld) ?? .null

        let routes = [NetworkStoreKey.globalIPv4, NetworkStoreKey.globalIPv6].compactMap { store[$0] }
        var notices = arguments.notices
        if routes.isEmpty {
            notices.append("macOS publishes no primary network interface or router.")
        }
        if store[NetworkStoreKey.globalDNS] == nil { notices.append("macOS publishes no DNS servers for general use.") }
        if !withheld.isEmpty {
            notices.append("Not shown, because it can hold secrets: \(withheld.sorted().joined(separator: ", ")).")
        }

        let whole = Value.object([
            "SCDynamicStoreCopyMultiple": .object(store.mapValues(Value.object)),
            "SCDynamicStoreCopyProxies": proxies,
        ])
        let text = ToolStandard.fitting(page.limit) { size in
            var positions: [String] = []
            let shown = Self.listsPaged(whole, limit: size, offset: page.offset, path: [], notices: &positions)
            return ToolStandard.withNotices(
                notices + positions.sorted(), render(reading, shown.objectValue ?? [:]))
        }
        let interfaces = Set(routes.compactMap { $0[kSCDynamicStorePropNetPrimaryInterface as String]?.stringValue })
        return SystemReply(text, objects: interfaces.sorted().map { TouchedObject(name: $0) })
    }

    private static func entriesInUse(of store: [String: Record]) -> [String: Record] {
        func named(_ entry: Record, service: String?) -> Record {
            guard let service else { return entry }
            let settings = store[NetworkStoreKey.setup(ofService: service)]
            let name =
                settings?[kSCPropUserDefinedName as String]
                ?? .string(settings == nil ? "none: not in the network settings" : "none given in the network settings")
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

    private static func withoutSecrets(
        _ value: Value, field: String = "", withheld: inout Set<String>
    ) -> Value? {
        switch value {
        case .object(let fields):
            var kept: Record = [:]
            for (name, entry) in fields { kept[name] = withoutSecrets(entry, field: name, withheld: &withheld) }
            return .object(kept)
        case .array(let entries):
            return .array(entries.compactMap { withoutSecrets($0, field: field, withheld: &withheld) })
        case _ where withheldProxyKeys.contains(field):
            withheld.insert(field)
            return nil
        case .string(let address) where field == configurationURLKey:
            guard let origin = webOrigin(of: address) else {
                withheld.insert(field)
                return nil
            }
            if origin != address { withheld.insert("all but the scheme, host and port of \(field)") }
            return .string(origin)
        case .string(let text) where !isPlainHostPattern(text):
            withheld.insert(field)
            return nil
        default:
            return value
        }
    }

    private static func isPlainHostPattern(_ text: String) -> Bool {
        text.allSatisfy { $0.isLetter || $0.isNumber || ".-_*:/[] ".contains($0) }
    }

    private static func webOrigin(of address: String) -> String? {
        guard let parts = URLComponents(string: address, encodingInvalidCharacters: false),
            let scheme = parts.scheme, ["http", "https"].contains(scheme.lowercased()),
            let host = parts.percentEncodedHost, !host.isEmpty, !host.contains("%"),
            address.count(where: { $0 == "@" }) == (parts.user == nil ? 0 : 1)
        else { return nil }
        return "\(scheme)://\(host)" + (parts.port.map { ":\($0)" } ?? "")
    }

    private static func listsPaged(
        _ value: Value, limit: Int, offset: Int, path: [String], notices: inout [String]
    ) -> Value {
        switch value {
        case .object(let fields):
            var kept: Record = [:]
            for (name, entry) in fields {
                kept[name] = listsPaged(entry, limit: limit, offset: offset, path: path + [name], notices: &notices)
            }
            return .object(kept)
        case .array(let entries):
            let shown = entries.enumerated().dropFirst(offset).prefix(limit).map { index, entry in
                listsPaged(entry, limit: limit, offset: offset, path: path + [String(index)], notices: &notices)
            }
            let things = "entries of \(path.dropFirst().joined(separator: " > "))"
            if let position = Notice.page(offset: offset, count: shown.count, total: entries.count, things: things) {
                notices.append(position)
            }
            return .array(shown)
        default:
            return value
        }
    }
}
