import Foundation

extension ToolCatalog {

    public static let overviewName = "system_get_overview"
    public static let thermalName = "system_get_thermal_state"

    static let overview = SystemTool(
        Tool(
            name: overviewName,
            title: "System overview",
            description: "Reads the machine as a whole: Mac model, macOS version, boot time, chip, CPU ticks, memory statistics, swap, memory pressure and load averages.",
            inputSchema: Schema.object(properties: [:]),
            annotations: .readOnly, effect: .read, on: "machine")
    ) { tools, reading, _ in try tools.overview(reading) }

    static let thermal = SystemTool(
        Tool(
            name: thermalName,
            title: "Thermal state and Low Power Mode",
            description: "Reads the thermal state, Low Power Mode and the CPU power limits.",
            inputSchema: Schema.object(properties: [:]),
            annotations: .readOnly, effect: .read, on: "machine")
    ) { tools, reading, _ in try tools.thermal(reading) }
}

extension SystemTools {

    func overview(_ reading: Record) throws -> SystemReply {
        SystemReply(render(reading, try source.machine()), objects: [])
    }

    func thermal(_ reading: Record) throws -> SystemReply {
        SystemReply(render(reading, try source.thermal()), objects: [])
    }
}
