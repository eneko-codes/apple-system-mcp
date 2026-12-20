import Foundation

public enum SystemMCPServer {

    public static let name = "apple-system-mcp"
    public static let version = "1.0.0"

    public static func run(source: any SystemSource = DarwinSystemSource()) async {
        Diagnostics.started(version: version)
        await serveStandardStreams(
            handler: handler(tools: SystemTools(source: source), log: CallLog(server: name).append))
    }

    public static func handler(tools: SystemTools, log: @escaping @Sendable (String) -> Void) -> MCPHandler {
        MCPHandler(
            name: name, version: version,
            catalog: ToolCatalog.all(), tools: tools, log: log)
    }
}
