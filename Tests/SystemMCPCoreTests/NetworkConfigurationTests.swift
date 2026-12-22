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
        #expect(result.text.contains("https://pac.example.com/proxy.pac"))
        #expect(result.text.contains("proxy.example.com"))
        #expect(result.text.contains("socks.example.com"))
        let notice = result.text.components(separatedBy: "\n\n").first ?? ""
        for field in ["HTTPUser", "SOCKSUser", "ProxyAutoConfigJavaScript", "ProxyAutoConfigURLString"] {
            #expect(notice.contains(field), "\(field) is not announced")
        }
    }

    @Test("A URL without credentials is shown whole and announces nothing; one that cannot be read is withheld")
    func plainConfigurationURL() async {
        let plain = await read(Self.connected, proxies: ["ProxyAutoConfigURLString": "http://pac.example.com/proxy.pac"])
        #expect(plain.text.hasPrefix("{"))
        #expect(plain.text.contains("http://pac.example.com/proxy.pac"))
        let broken = await read(Self.connected, proxies: ["ProxyAutoConfigURLString": "http://user:invented password@[bad"])
        #expect(!broken.text.contains("invented password"))
    }

    @Test("A very long list is shortened with its real length stated, and the result stays readable")
    func longLists() async {
        let hosts = (0..<3_000).map { Value.string("host-\($0).corp.example.com") }
        let result = await read(Self.connected, proxies: ["ExceptionsList": .array(hosts)])
        #expect(result.text.utf16.count <= ToolStandard.longestResult)
        #expect(result.text.contains("of the 3000 entries of ExceptionsList"))
        #expect(entry(result, "State:/Network/Global/IPv4") != nil)
    }
}
