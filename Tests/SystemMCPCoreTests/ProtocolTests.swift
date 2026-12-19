import Dispatch
import Foundation
import Synchronization
import Testing

@testable import SystemMCPCore

@Suite("Protocol over this server's tools")
struct ProtocolTests {
    private func handler(
        source: FakeSystemSource = FakeSystemSource(), timeout: Duration = SystemTools.defaultTimeout,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) -> MCPHandler {
        SystemMCPServer.handler(
            tools: SystemTools(
                source: source, timeout: timeout, processID: invented.processID,
                binaryPath: invented.binaryPath),
            log: log)
    }

    private func decode(_ line: String?) throws -> [String: Value] {
        let text = try #require(line)
        let value = try JSONDecoder().decode(Value.self, from: Data(text.utf8))
        return try #require(value.objectValue)
    }

    private func result(_ line: String?) throws -> [String: Value] {
        try #require(try decode(line)["result"]?.objectValue)
    }

    @Test("server/discover names the server, its tools capability and its instructions")
    func discoverDescribesServer() async throws {
        let reply = await handler().respond(
            to: #"{"jsonrpc":"2.0","id":0,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#)
        let body = try result(reply)
        let serverInfo = body["_meta"]?.objectValue?["io.modelcontextprotocol/serverInfo"]?.objectValue
        #expect(serverInfo?["name"]?.stringValue == SystemMCPServer.name)
        #expect(serverInfo?["version"]?.stringValue == SystemMCPServer.version)
        #expect(body["instructions"]?.stringValue == SystemMCPServer.instructions)
        #expect(body["capabilities"]?.objectValue?["tools"]?.objectValue?["listChanged"]?.boolValue == false)
    }

    @Test("tools/list returns every tool with its schema and read-only annotation")
    func toolsList() async throws {
        let reply = await handler().respond(to: #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#)
        let tools = try #require(try result(reply)["tools"]?.arrayValue)
        #expect(tools.compactMap { $0.objectValue?["name"]?.stringValue } == ToolCatalog.all().map(\.name))
        for tool in tools {
            let fields = try #require(tool.objectValue)
            #expect(fields["inputSchema"]?.objectValue?["type"]?.stringValue == "object")
            #expect(fields["annotations"]?.objectValue?["readOnlyHint"]?.boolValue == true)
            #expect(fields["description"]?.stringValue?.isEmpty == false)
        }
    }

    @Test("tools/call returns the tool's text as one text content item")
    func toolsCall() async throws {
        let reply = await handler().respond(
            to: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"system_status","arguments":{}}}"#)
        let body = try result(reply)
        #expect(body["isError"]?.boolValue == false)
        let content = try #require(body["content"]?.arrayValue?.first?.objectValue)
        #expect(content["type"]?.stringValue == "text")
        #expect(content["text"]?.stringValue?.contains("\"version\":\"\(SystemMCPServer.version)\"") == true)
    }

    @Test("An unknown tool is the protocol error the specification names, not a tool result")
    func unknownToolIsProtocolError() async throws {
        let reply = await handler().respond(
            to: #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"nope"}}"#)
        #expect(try decode(reply)["error"]?.objectValue?["code"] == -32602)
    }

    @Test("A reply is a single line however many lines the text has")
    func replyIsOneLine() async throws {
        let reply = try #require(
            await handler().respond(
                to: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"system_status"}}"#))
        #expect(!reply.contains("\n"))
        #expect(try result(reply)["content"] != nil)
    }

    private final class Collected: Sendable {
        private let lines = Mutex<[String]>([])
        var all: [String] { lines.withLock { $0 } }
        func add(_ line: String) { lines.withLock { $0.append(line) } }
    }

    private func ids(_ lines: [String]) throws -> [Int] {
        try lines.compactMap { try decode($0)["id"]?.intValue }
    }

    @Test("A call that is stuck does not hold up the ones behind it", .timeLimit(.minutes(1)))
    func stuckCallDoesNotBlockOthers() async throws {
        let gate = DispatchSemaphore(value: 0)
        let source = FakeSystemSource { $0.blockProcessTable = gate }
        defer { gate.signal(); gate.signal() }

        let collected = Collected()
        let input = AsyncStream<String> { continuation in
            continuation.yield(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"system_list_processes"}}"#)
            continuation.yield(#"{"jsonrpc":"2.0","id":2,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#)
            continuation.finish()
        }
        await serve(
            lines: input, handler: handler(source: source, timeout: .milliseconds(300)),
            write: { collected.add($0) })

        #expect(try ids(collected.all) == [2, 1])
        #expect(try result(collected.all.last)["isError"]?.boolValue == true)
    }

    @Test("The call log names the process and never holds an argument or what it contained")
    func logHoldsNoArguments() async throws {
        let source = FakeSystemSource {
            $0.details[10] = ["pbi_pid": 10, "pbi_uid": 501, "pbi_comm": "alpha"]
            $0.argumentsByPID[10] = ["/bin/alpha", "--note", "invented-visible-text", "--token", "invented-secret-text"]
        }
        let logged = Collected()
        let reply = await handler(source: source, log: { logged.add($0) }).respond(
            to: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"system_get_process","arguments":{"pid":10,"include_arguments":true}}}"#)
        #expect(try result(reply)["isError"]?.boolValue == false)
        let line = try #require(logged.all.first)
        #expect(logged.all.count == 1)
        #expect(line.contains(#""tool":"system_get_process""#) && line.contains(#""effect":"read""#))
        #expect(line.contains(#""name":"alpha""#) && line.contains(#""identifier":"10""#))
        for text in ["include_arguments", "invented-visible-text", "invented-secret-text", "--token"] {
            #expect(!line.contains(text), "\(text)")
        }
    }
}
