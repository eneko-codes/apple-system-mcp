import Foundation

extension ToolCatalog {

    public static let statusName = "system_status"

    static let status = SystemTool(
        Tool(
            name: statusName,
            title: "System server status",
            description: "Reports that this server is running and how many processes it can see and read.",
            inputSchema: Schema.object(properties: [:]),
            annotations: .readOnly, effect: .read, on: "server")
    ) { tools, reading, _ in tools.status(reading) }
}

extension SystemTools {

    func status(_ reading: Record) -> SystemReply {
        var fields: Record = [
            "server": .string(SystemMCPServer.name), "version": .string(SystemMCPServer.version),
            "binary": .string(binaryPath), "pid": .int(Int(processID)),
        ]
        fields["kern.osproductversion"] = .orFailure { try source.machine()["kern.osproductversion"] ?? .null }
        fields["processes"] = .orFailure {
            let table = try source.processTable()
            return .object([
                "visible": .int(table.count),
                "readable": .int(table.filter { $0[Field.footprint] != nil }.count),
            ])
        }
        return SystemReply(render(reading, fields), objects: [])
    }
}
