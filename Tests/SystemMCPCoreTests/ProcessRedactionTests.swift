import Foundation
import Testing

@testable import SystemMCPCore

@Suite("Masking of secrets in command-line arguments, best effort")
struct ProcessRedactionTests {
    private func redact(_ arguments: [String]) -> [String] { ProcessArguments.redact(arguments) }

    private static let masked = ProcessArguments.redacted

    @Test("A flag that names a secret masks the argument after it, and a flag after it is not swallowed")
    func flagThenValue() {
        #expect(redact(["tool", "--token", "invented-value", "--verbose"]) == ["tool", "--token", Self.masked, "--verbose"])
        #expect(redact(["tool", "--api-key", "k", "run"]) == ["tool", "--api-key", Self.masked, "run"])
        #expect(redact(["tool", "--password", "--verbose"]) == ["tool", "--password", "--verbose"])
        #expect(redact(["tool", "--password", "--verbose=1"]) == ["tool", "--password", "--verbose=1"])
    }

    @Test("A value that starts with a dash but is no option is still masked")
    func dashedValue() {
        #expect(redact(["tool", "--password", "-x7!invented"]) == ["tool", "--password", Self.masked])
    }

    @Test("key=value forms are masked whether or not they start with dashes")
    func keyValueForms() {
        #expect(redact(["tool", "--password=hunter2"]) == ["tool", "--password=\(Self.masked)"])
        #expect(redact(["tool", "API_KEY=abc", "TOKEN=x"]) == ["tool", "API_KEY=\(Self.masked)", "TOKEN=\(Self.masked)"])
        #expect(redact(["tool", "--Auth-Token=abc"]) == ["tool", "--Auth-Token=\(Self.masked)"])
        #expect(
            redact(["docker", "run", "-e", "DB_PASSWORD=invented", "image"])
                == ["docker", "run", "-e", "DB_PASSWORD=\(Self.masked)", "image"])
    }

    @Test("Names are compared as whole words, including across camelCase and separators")
    func wordMatching() {
        #expect(ProcessArguments.words(in: "--apiKey") == ["api", "key"])
        #expect(ProcessArguments.words(in: "SECRET_ACCESS_KEY") == ["secret", "access", "key"])
        #expect(redact(["tool", "--apiKey=abc"]) == ["tool", "--apiKey=\(Self.masked)"])
        #expect(redact(["tool", "--private-key", "/tmp/k"]) == ["tool", "--private-key", Self.masked])
        #expect(!ProcessArguments.looksSecret(name: "--author"))
        #expect(!ProcessArguments.looksSecret(name: "--keyboard-layout"))
        #expect(ProcessArguments.looksSecret(name: "--key"))
    }

    @Test("An Authorization header is masked in each form curl takes it")
    func authorizationHeaders() {
        #expect(
            redact(["curl", "-H", "Authorization: Bearer invented-bearer-1", "https://example.test"])
                == ["curl", "-H", "Authorization: \(Self.masked)", "https://example.test"])
        #expect(
            redact(["curl", "--header=Authorization: Bearer invented-bearer-2"])
                == ["curl", "--header=Authorization: \(Self.masked)"])
        #expect(
            redact(["curl", "--header", "authorization:Basic aW52ZW50ZWQ6dmFsdWU="])
                == ["curl", "--header", "authorization: \(Self.masked)"])
        #expect(
            redact(["curl", "-H", "Proxy-Authorization: Bearer invented-bearer-3"])
                == ["curl", "-H", "Proxy-Authorization: \(Self.masked)"])
        #expect(redact(["curl", "-H", "X-Api-Key: invented-key"]) == ["curl", "-H", "X-Api-Key: \(Self.masked)"])
        #expect(
            redact(["curl", "-H", "Cookie: session=invented; theme=dark"])
                == ["curl", "-H", "Cookie: \(Self.masked)"])
        #expect(redact(["curl", "-H", "Accept: application/json"]) == ["curl", "-H", "Accept: application/json"])
    }

    @Test("A user and password given with -u or --user lose the password and keep the user")
    func userAndPassword() {
        #expect(redact(["curl", "-u", "alice:invented"]) == ["curl", "-u", "alice:\(Self.masked)"])
        #expect(redact(["curl", "--user", "alice:invented"]) == ["curl", "--user", "alice:\(Self.masked)"])
        #expect(redact(["curl", "--user=alice:invented"]) == ["curl", "--user=alice:\(Self.masked)"])
        #expect(redact(["curl", "-ualice:invented"]) == ["curl", "-ualice:\(Self.masked)"])
        #expect(redact(["curl", "--proxy-user", "bob:invented"]) == ["curl", "--proxy-user", "bob:\(Self.masked)"])
        #expect(redact(["curl", "-u", "alice"]) == ["curl", "-u", "alice"])
        #expect(redact(["ps", "-u", "root"]) == ["ps", "-u", "root"])
    }

    @Test("A password given after -p to the MySQL clients is masked, attached or not, and a port is not")
    func shortPasswordFlag() {
        #expect(
            redact(["mysql", "-u", "root", "-pinvented", "database"])
                == ["mysql", "-u", "root", "-p\(Self.masked)", "database"])
        #expect(redact(["mysqldump", "-p", "invented", "database"]) == ["mysqldump", "-p", Self.masked, "database"])
        #expect(redact(["mysql", "-p", "--host=db.test"]) == ["mysql", "-p", "--host=db.test"])
        #expect(redact(["ssh", "-p", "22", "host"]) == ["ssh", "-p", "22", "host"])
        #expect(redact(["ssh", "-p2222", "host"]) == ["ssh", "-p2222", "host"])
        #expect(redact(["docker", "run", "-p8080:80", "image"]) == ["docker", "run", "-p8080:80", "image"])
    }

    @Test("Flags that are secrets by a single word are masked: key, pass, pwd, passin")
    func shortSecretWords() {
        #expect(redact(["tool", "--key", "invented"]) == ["tool", "--key", Self.masked])
        #expect(redact(["tool", "--pass", "invented"]) == ["tool", "--pass", Self.masked])
        #expect(redact(["tool", "--pwd=invented"]) == ["tool", "--pwd=\(Self.masked)"])
        #expect(redact(["openssl", "enc", "-pass", "pass:invented"]) == ["openssl", "enc", "-pass", Self.masked])
        #expect(redact(["openssl", "req", "-passin", "pass:invented"]) == ["openssl", "req", "-passin", Self.masked])
    }

    @Test("A property given with -D keeps its name and loses its value when the name is a secret")
    func javaProperties() {
        #expect(
            redact(["java", "-Dpassword=invented", "-jar", "app.jar"])
                == ["java", "-Dpassword=\(Self.masked)", "-jar", "app.jar"])
        #expect(
            redact(["java", "-Djavax.net.ssl.keyStorePassword=invented"])
                == ["java", "-Djavax.net.ssl.keyStorePassword=\(Self.masked)"])
        #expect(redact(["java", "-Dfile.encoding=UTF-8"]) == ["java", "-Dfile.encoding=UTF-8"])
    }

    @Test("A secret in a query string or a fragment is masked and the rest of the address is kept")
    func queryStrings() {
        #expect(
            redact(["tool", "https://example.test/db?sslmode=require&password=invented&user=app"])
                == ["tool", "https://example.test/db?sslmode=require&password=\(Self.masked)&user=app"])
        #expect(
            redact(["tool", "--url=https://example.test/cb?access_token=invented"])
                == ["tool", "--url=https://example.test/cb?access_token=\(Self.masked)"])
        #expect(
            redact(["tool", "https://example.test/cb#access_token=invented"])
                == ["tool", "https://example.test/cb#access_token=\(Self.masked)"])
    }

    @Test("A secret inside JSON given as an argument is masked, nested or in a header")
    func jsonArguments() {
        #expect(
            redact(["node", "server.js", #"{"apiKey":"invented","port":8080}"#])
                == ["node", "server.js", #"{"apiKey":"\#(Self.masked)","port":8080}"#])
        #expect(
            redact(["claude", "--mcp-config", #"{"mcpServers":{"x":{"headers":{"Authorization":"Bearer invented"}}}}"#])
                == ["claude", "--mcp-config", #"{"mcpServers":{"x":{"headers":{"Authorization":"\#(Self.masked)"}}}}"#])
        #expect(
            redact(["tool", #"{"headers":"Authorization: Bearer invented"}"#])
                == ["tool", #"{"headers":"Authorization: \#(Self.masked)"}"#])
    }

    @Test("A secret assigned in code given as an argument is masked")
    func codeArguments() {
        #expect(
            redact(["python3", "-c", "import os; token = 'invented'; print(1)"])
                == ["python3", "-c", "import os; token = '\(Self.masked)'; print(1)"])
        #expect(redact(["node", "-e", #"const secret="invented";"#]) == ["node", "-e", #"const secret="\#(Self.masked)";"#])
    }

    private static let credentialFormats: [(prefix: String, body: String)] = [
        ("gh" + "p_", "inventedinventedinvented"), ("github_" + "pat_", "inventedinvented"),
        ("gl" + "pat-", "inventedinvented"), ("s" + "k-", "inventedinventedinvented"),
        ("s" + "k_live_", "inventedinvented"), ("xo" + "xb-", "1111-inventedinvented"),
        ("h" + "f_", "inventedinventedinvented"), ("np" + "m_", "inventedinventedinvented"),
        ("py" + "pi-", "inventedinvented"), ("AK" + "IA", "INVENTED0001"),
        ("AI" + "za", "InventedInventedInvented"), ("ya" + "29.", "inventedinvented"),
        ("ey" + "J", "hbGciOiJub25lIn0.eyJpbnZlbnRlZCI6MX0.inventedsignature"),
    ]

    @Test("Each well-known credential format is masked on its own, after a flag and inside a longer argument", arguments: credentialFormats)
    func credentialFormat(_ format: (prefix: String, body: String)) {
        let token = format.prefix + format.body
        #expect(redact(["tool", token]) == ["tool", Self.masked], "\(format.prefix)")
        #expect(redact(["tool", "--flag=\(token)"]) == ["tool", "--flag=\(Self.masked)"], "\(format.prefix)")
        #expect(redact(["tool", "prefix:\(token):suffix"]) == ["tool", "prefix:\(Self.masked):suffix"], "\(format.prefix)")
    }

    @Test("A password inside a URL is masked and the user is kept")
    func urlCredentials() {
        #expect(
            redact(["tool", "https://user:hunter2@example.test/path"])
                == ["tool", "https://user:\(Self.masked)@example.test/path"])
        #expect(
            redact(["tool", "--url=postgres://app:pw@db.test/x"])
                == ["tool", "--url=postgres://app:\(Self.masked)@db.test/x"])
    }

    @Test("The program's own path and ordinary arguments pass through untouched")
    func ordinaryArguments() {
        let ordinary = [
            "/usr/bin/tool", "--verbose", "-n", "5", "--path=/tmp/x", "https://example.test/a@b",
            "email@example.test", "--keyboard-layout", "us", "--author", "Someone", "--monkey", "x",
            "-p", "8080", "--sort-by", "name", "task-sk-id", "risk-free", "--port=8080", "-Xmx2g",
            "https://example.test/path?page=2&sort=asc", "{\"port\":8080}", "-5",
        ]
        #expect(redact(ordinary) == ordinary)
    }
}
