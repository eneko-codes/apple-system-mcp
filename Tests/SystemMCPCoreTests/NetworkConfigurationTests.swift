import Foundation
import Testing

@testable import SystemMCPCore

@Suite("Network configuration")
struct NetworkConfigurationTests {
    private static let connected: [String: Record] = [
        "State:/Network/Global/IPv4": [
            "PrimaryInterface": "en0", "PrimaryService": "INVENTED-1", "Router": "192.0.2.1",
        ],
        "State:/Network/Global/DNS": ["ServerAddresses": ["192.0.2.53", "2001:db8::53"]],
        "State:/Network/Service/INVENTED-1/DNS": ["ServerAddresses": ["192.0.2.53"]],
        "State:/Network/Service/INVENTED-2/DNS": [
            "ServerAddresses": ["198.51.100.53"], "SupplementalMatchDomains": ["corp.example.com"],
        ],
        "Setup:/Network/Service/INVENTED-1": ["UserDefinedName": "Invented Wi-Fi"],
        "Setup:/Network/Service/INVENTED-2": ["UserDefinedName": "Invented VPN"],
    ]

    private func read(_ store: [String: Record], proxies: Value = .object([:])) async -> ToolResult {
        await call(
            ToolCatalog.networkConfigurationName,
            source: FakeSystemSource {
                $0.networkStore = store
                $0.proxies = proxies
            })
    }

    private func entry(_ result: ToolResult, _ key: String) -> Record? {
        result.json["SCDynamicStoreCopyMultiple"]?.objectValue?[key]?.objectValue
    }

    @Test("The router, the interface, the DNS servers and the service's name are read, with no notice")
    func connected() async {
        let result = await read(Self.connected)
        #expect(!result.isError)
        #expect(result.text.hasPrefix("{"))
        let route = entry(result, "State:/Network/Global/IPv4")
        #expect(route?["Router"]?.stringValue == "192.0.2.1")
        #expect(route?["service_name"]?.stringValue == "Invented Wi-Fi")
        #expect(entry(result, "State:/Network/Global/DNS")?["ServerAddresses"]?.arrayValue?.count == 2)
        #expect(result.objects == [TouchedObject(name: "en0")])
    }

    @Test("A service with DNS servers for some domains only, such as a VPN, is shown by name; the others are not repeated")
    func servicesWithTheirOwnDomains() async {
        let result = await read(Self.connected)
        let service = entry(result, "State:/Network/Service/INVENTED-2/DNS")
        #expect(service?["service_name"]?.stringValue == "Invented VPN")
        #expect(service?["SupplementalMatchDomains"]?.arrayValue?.compactMap(\.stringValue) == ["corp.example.com"])
        #expect(entry(result, "State:/Network/Service/INVENTED-1/DNS") == nil)
        #expect(entry(result, "Setup:/Network/Service/INVENTED-1") == nil)
    }

    @Test("A service that is not in the network settings says so instead of showing a bare identifier")
    func serviceWithoutName() async {
        var store = Self.connected
        store["Setup:/Network/Service/INVENTED-2"] = nil
        let service = entry(await read(store), "State:/Network/Service/INVENTED-2/DNS")
        #expect(service?["service_name"]?.stringValue?.contains("not in the network settings") == true)
    }

    @Test("A Mac with no connection says so before the data")
    func disconnected() async {
        let result = await read([:])
        #expect(!result.isError)
        #expect(result.text.contains("macOS publishes no primary network interface or router"))
        #expect(result.text.contains("macOS publishes no DNS servers"))
    }

    @Test("Proxy user names, scripts and URL credentials are withheld at every depth, and the result says which")
    func proxySecrets() async {
        let result = await read(
            Self.connected,
            proxies: [
                "HTTPEnable": 1, "HTTPProxy": "proxy.example.com", "HTTPPort": 8080, "HTTPUser": "invented-user",
                "ProxyAutoConfigURLString": "https://invented-user:invented-password@pac.example.com/proxy.pac?k=invented-query#invented-fragment",
                "ProxyAutoConfigJavaScript": "invented-script",
                "__SCOPED__": ["en0": ["SOCKSUser": "invented-user", "SOCKSProxy": "socks.example.com"]],
            ])
        for secret in ["invented-user", "invented-password", "invented-query", "invented-fragment", "invented-script"] {
            #expect(!result.text.contains(secret), "\(secret) is shown")
        }
        #expect(result.text.contains("\"ProxyAutoConfigURLString\":\"https://pac.example.com\""))
        #expect(!result.text.contains("proxy.pac"))
        #expect(result.text.contains("proxy.example.com"))
        #expect(result.text.contains("socks.example.com"))
        let notice = result.text.components(separatedBy: "\n\n").first ?? ""
        for field in ["HTTPUser", "SOCKSUser", "ProxyAutoConfigJavaScript", "ProxyAutoConfigURLString"] {
            #expect(notice.contains(field), "\(field) is not announced")
        }
    }

    @Test("An address with nothing but a host is shown and announces nothing")
    func plainConfigurationURL() async {
        let plain = await read(Self.connected, proxies: ["ProxyAutoConfigURLString": "http://pac.example.com:8080"])
        #expect(plain.text.hasPrefix("{"))
        #expect(plain.text.contains("http://pac.example.com:8080"))
    }

    @Test("Credentials in an address written in an unusual form are withheld, and the result says so", arguments: [
        "invented-user:invented-password@pac.example.com/proxy.pac",
        "invented-user:invented-password@pac.example.com:8080",
        "http:/invented-user:invented-password@pac.example.com/p.pac",
        "http://invented-user:12/34@pac.example.com/p.pac",
        "http://a@invented-user:12/invented-password@pac.example.com/p.pac",
        "http://invented-user:invented password@[bad", "file:///Users/invented-user/proxy.pac",
        "http://invented-user%3Ainvented-password%40pac.example.com/",
    ])
    func unusualAddresses(_ address: String) async {
        for field in ["ProxyAutoConfigURLString", "HTTPProxy"] where field != "HTTPProxy" || address.contains("@") {
            let result = await read(Self.connected, proxies: [field: .string(address)])
            #expect(!result.text.contains("invented-user"), "\(field)")
            #expect(!result.text.contains("password"), "\(field)")
            #expect(result.text.hasPrefix("Not shown, because it can hold secrets: \(field)."))
        }
        guard address.contains("@") else { return }
        let listed = await read(
            Self.connected,
            proxies: ["__SUPPLEMENTAL__": [["ExceptionsList": [.string(address), "*.example.com"]]]])
        #expect(!listed.text.contains("invented-user"))
        #expect(listed.text.contains("*.example.com"))
        #expect(listed.text.hasPrefix("Not shown, because it can hold secrets: ExceptionsList."))
    }

    @Test("A host field that carries a query or an escaped character is withheld; ordinary patterns are not")
    func hostFields() async {
        let result = await read(
            Self.connected,
            proxies: [
                "HTTPProxy": "http://proxy.example.com/?key=invented-password", "SOCKSProxy": "invented-user%40example.com",
                "ExceptionsList": ["*.local", "192.0.2/24", "[2001:db8::1]"],
            ])
        #expect(!result.text.contains("invented-"))
        #expect(result.text.hasPrefix("Not shown, because it can hold secrets: HTTPProxy, SOCKSProxy."))
        #expect(result.text.contains("192.0.2/24"))
        #expect(result.text.contains("[2001:db8::1]"))
    }

    @Test("A list inside a list entry is paged too")
    func nestedLists() async {
        let hosts = (0..<5_000).map { Value.string("host-\($0).corp.example.com") }
        let result = await read(Self.connected, proxies: ["__SUPPLEMENTAL__": [["ExceptionsList": .array(hosts)]]])
        #expect(result.text.hasPrefix("Showing 1–100 of 5000 entries of __SUPPLEMENTAL__ > 0 > ExceptionsList. Pass offset=100"))
    }

    @Test("A long list comes in pages that join up, each notice naming the list and the next offset")
    func longLists() async {
        let hosts = (0..<250).map { Value.string("host-\($0).corp.example.com") }
        let source = FakeSystemSource {
            $0.networkStore = Self.connected
            $0.proxies = ["ExceptionsList": .array(hosts)]
        }
        func hostsShown(_ result: ToolResult) -> [Value] {
            result.json["SCDynamicStoreCopyProxies"]?.objectValue?["ExceptionsList"]?.arrayValue ?? []
        }
        let first = await call(ToolCatalog.networkConfigurationName, source: source)
        #expect(first.text.hasPrefix("Showing 1–100 of 250 entries of ExceptionsList. Pass offset=100 for the next page.\n\n"))
        let rest = await call(ToolCatalog.networkConfigurationName, ["offset": 100, "limit": 1000], source: source)
        #expect(hostsShown(first) + hostsShown(rest) == hosts)
    }

    @Test("The largest page still fits a result with its data readable")
    func longestPage() async {
        let hosts = (0..<3_000).map { Value.string(String(repeating: "h", count: 60) + "\($0).example.com") }
        let source = FakeSystemSource {
            $0.networkStore = Self.connected
            $0.proxies = ["ExceptionsList": .array(hosts)]
        }
        let result = await call(ToolCatalog.networkConfigurationName, ["limit": 1000], source: source)
        #expect(result.text.utf16.count <= ToolStandard.longestResult)
        #expect(entry(result, "State:/Network/Global/IPv4") != nil)
    }
}
