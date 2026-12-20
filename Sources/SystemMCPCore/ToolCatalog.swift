import Foundation

public enum ToolCatalog {

    public static let statusName = "system_status"
    public static let overviewName = "system_get_overview"
    public static let processesName = "system_list_processes"
    public static let processName = "system_get_process"
    public static let networkName = "system_list_network"
    public static let volumesName = "system_list_volumes"
    public static let connectionsName = "system_list_connections"
    public static let batteryName = "system_get_battery"
    public static let disksName = "system_list_disk_io_statistics"
    public static let adapterName = "system_get_power_adapter"
    public static let assertionsName = "system_list_power_assertions"
    public static let eventsName = "system_list_scheduled_power_events"
    public static let thermalName = "system_get_thermal_state"

    public static let pidRange = 0...10_000_000
    public static let portRange = 1...65_535

    public static let offsetRange = 0...10_000_000
    public static let processLimitRange = 1...60
    public static let defaultProcessLimit = 25
    public static let connectionLimitRange = 1...60
    public static let defaultConnectionLimit = 25
    public static let interfaceLimitRange = 1...30
    public static let defaultInterfaceLimit = 8
    public static let volumeLimitRange = 1...40
    public static let defaultVolumeLimit = 20
    public static let diskLimitRange = 1...30
    public static let defaultDiskLimit = 10
    public static let childLimitRange = 1...400
    public static let defaultChildLimit = 100
    public static let assertionLimitRange = 1...40
    public static let defaultAssertionLimit = 10
    public static let eventLimitRange = 1...100
    public static let defaultEventLimit = 25

    public static let maxCharactersRange = 1...(ToolStandard.longestResult / 2)
    public static let defaultMaxCharacters = ToolStandard.usualPage

    public static let processSortKeys = ["cpu_time", "memory", "name", "pid"]
    public static let socketStates = ["listening", "established", "all"]
    public static let socketProtocols = ["tcp", "udp", "all"]

    public static func all() -> [Tool] {
        [
            status, overview, processes, process, network, volumes, connections, battery, disks,
            adapter, assertions, events, thermal,
        ]
    }

    private static func object(properties: [String: Value], required: [String] = []) -> Value {
        var schema: [String: Value] = [
            "type": .string("object"),
            "properties": .object(properties),
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        schema["additionalProperties"] = .bool(false)
        return .object(schema)
    }

    private static func string(_ description: String) -> Value {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func integer(
        _ description: String, range: ClosedRange<Int>, default def: Int? = nil
    ) -> Value {
        var schema: [String: Value] = [
            "type": .string("integer"), "description": .string(description),
            "minimum": .int(range.lowerBound), "maximum": .int(range.upperBound),
        ]
        if let def { schema["default"] = .int(def) }
        return .object(schema)
    }

    private static func boolean(_ description: String, default def: Bool) -> Value {
        .object([
            "type": .string("boolean"), "description": .string(description),
            "default": .bool(def),
        ])
    }

    private static func choice(_ description: String, _ values: [String], default def: String)
        -> Value
    {
        .object([
            "type": .string("string"), "enum": .array(values.map { .string($0) }),
            "default": .string(def), "description": .string(description),
        ])
    }

    private static func limit(_ things: String, range: ClosedRange<Int>, default def: Int) -> Value {
        integer("Number of \(things) to list.", range: range, default: def)
    }

    private static let offset = integer(
        "Number of rows to skip.",
        range: offsetRange, default: 0)

    private static let readOnly = Tool.Annotations(
        readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)

    static let status = Tool(
        name: statusName,
        title: "System server status",
        description: "Reports that this server is running and how many processes it can see and read.",
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "server")

    static let overview = Tool(
        name: overviewName,
        title: "System overview",
        description: "Reads the machine as a whole: macOS version, boot time, chip, CPU ticks, memory statistics, swap, memory pressure and load averages.",
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "machine")

    static let processes = Tool(
        name: processesName,
        title: "List processes with counters",
        description: "Lists running processes with their owners, paths and raw CPU and memory counters.",
        inputSchema: object(properties: [
            "sort_by": choice(
                "What to order the processes by.",
                processSortKeys, default: "cpu_time"),
            "name_contains": string("Only processes whose name contains this text."),
            "user": string("Only processes owned by this user name, or by this numeric uid."),
            "parent_pid": integer("Only the direct children of this process id.", range: pidRange),
            "limit": limit("processes", range: processLimitRange, default: defaultProcessLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "process")

    static let process = Tool(
        name: processName,
        title: "Inspect one process",
        description: "Reads one process by pid: its fields, path, working directory, open descriptors, child processes and, on request, its command-line arguments.",
        inputSchema: object(
            properties: [
                "pid": integer("Process id.", range: pidRange),
                "include_arguments": boolean(
                    "Also return the command-line arguments.",
                    default: false),
                "limit": limit("child pids", range: childLimitRange, default: defaultChildLimit),
                "offset": integer(
                    "Number of child pids to skip.",
                    range: offsetRange, default: 0),
                "character_offset": integer(
                    "Characters of the argument listing to skip.",
                    range: offsetRange, default: 0),
                "max_characters": integer(
                    "Characters of the argument listing to return.",
                    range: maxCharactersRange, default: defaultMaxCharacters),
            ], required: ["pid"]),
        annotations: readOnly, effect: .read, on: "process")

    static let network = Tool(
        name: networkName,
        title: "Network interfaces and counters",
        description: "Lists network interfaces with their addresses and cumulative traffic counters.",
        inputSchema: object(properties: [
            "include_inactive": boolean(
                "Also list interfaces that are down or idle.",
                default: false),
            "limit": limit("interfaces", range: interfaceLimitRange, default: defaultInterfaceLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "network interface")

    static let volumes = Tool(
        name: volumesName,
        title: "Mounted volumes and free space",
        description: "Lists mounted volumes with their sizes and free space.",
        inputSchema: object(properties: [
            "include_hidden": boolean("Also list system-internal volumes.", default: false),
            "limit": limit("volumes", range: volumeLimitRange, default: defaultVolumeLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "volume")

    static let connections = Tool(
        name: connectionsName,
        title: "Open TCP and UDP sockets by process",
        description: "Lists open TCP and UDP sockets with the process that owns each.",
        inputSchema: object(properties: [
            "state": choice(
                "Which sockets to list: waiting for traffic, TCP connections in use, or all.",
                socketStates, default: "listening"),
            "protocol": choice("Transport protocol to list.", socketProtocols, default: "all"),
            "pid": integer("Only the sockets of this process id.", range: pidRange),
            "port": integer("Only sockets whose local or remote port is this.", range: portRange),
            "limit": limit("sockets", range: connectionLimitRange, default: defaultConnectionLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "socket")

    static let battery = Tool(
        name: batteryName,
        title: "Battery and power source",
        description: "Reads the power sources: what the Mac runs on, battery charge and health, and the time remaining.",
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "power source")

    static let disks = Tool(
        name: disksName,
        title: "Disk counters",
        description: "Reads the cumulative I/O counters of each storage drive.",
        inputSchema: object(properties: [
            "limit": limit("storage drivers", range: diskLimitRange, default: defaultDiskLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "storage driver")

    static let adapter = Tool(
        name: adapterName,
        title: "External power adapter",
        description: "Reads the attached AC power adapter.",
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "power adapter")

    static let assertions = Tool(
        name: assertionsName,
        title: "Power assertions by process",
        description: "Lists the power assertions that keep this Mac or its display awake, by process.",
        inputSchema: object(properties: [
            "pid": integer("Only the assertions held by this process id.", range: pidRange),
            "limit": limit("processes", range: assertionLimitRange, default: defaultAssertionLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "process")

    static let events = Tool(
        name: eventsName,
        title: "Scheduled power events",
        description: "Lists the scheduled wake, power-on, sleep, shutdown and restart events.",
        inputSchema: object(properties: [
            "limit": limit("events", range: eventLimitRange, default: defaultEventLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "power event")

    static let thermal = Tool(
        name: thermalName,
        title: "Thermal state",
        description: "Reads the thermal state and the CPU power limits.",
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "machine")
}
