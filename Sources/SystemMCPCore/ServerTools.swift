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
        func failed(_ error: any Error) -> Value { .string(Self.failureSummary(error)) }
        fields["kern.osproductversion"] = Result { try source.machine()["kern.osproductversion"] ?? .null }
            .mapError { $0 }.get(orElse: failed)
        fields["processes"] =
            Result {
                let table = try source.processTable()
                return Value.object([
                    "visible": .int(table.count),
                    "readable": .int(table.filter { $0[Field.footprint] != nil }.count),
                ])
            }.get(orElse: failed)
        return SystemReply(render(reading, fields), objects: [])
    }

    static func failureSummary(_ error: any Error) -> String {
        switch error {
        case SystemSourceError.callFailed(let function, let code):
            return "not readable: \(function) failed (error code \(code))"
        case SystemSourceError.unexpectedShape(let function):
            return "not readable: \(function) answered in an unexpected shape"
        default:
            return "not readable: a system call failed"
        }
    }
}

extension Result where Success == Value {
    fileprivate func get(orElse fallback: (any Error) -> Value) -> Value {
        switch self {
        case .success(let value): return value
        case .failure(let error): return fallback(error)
        }
    }
}
