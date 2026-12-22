import Foundation

public enum ToolCatalog {

    public static let pidRange = 0...10_000_000
    public static let offsetRange = 0...10_000_000

    static let tools: [SystemTool] = [
        status, overview, processes, process, processArguments, processSignature, network,
        networkConfiguration, volumes, connections, battery, disks,
        adapter, assertions, events, thermal,
    ]

    public static func all() -> [Tool] { tools.map(\.tool) }
}
