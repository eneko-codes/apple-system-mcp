import Foundation

extension ToolCatalog {

    public static let batteryName = "system_get_battery"
    public static let adapterName = "system_get_power_adapter"
    public static let assertionsName = "system_list_power_assertions"
    public static let eventsName = "system_list_scheduled_power_events"
    public static let assertionLimitRange = 1...40
    public static let defaultAssertionLimit = 10
    public static let eventLimitRange = 1...100
    public static let defaultEventLimit = 25

    static let battery = SystemTool(
        Tool(
            name: batteryName,
            title: "Battery and power source",
            description: "Reads the power sources: what the Mac runs on, battery charge and health, and the time remaining.",
            inputSchema: Schema.object(properties: [:]),
            annotations: .readOnly, effect: .read, on: "power source")
    ) { tools, reading, _ in try tools.battery(reading) }

    static let adapter = SystemTool(
        Tool(
            name: adapterName,
            title: "External power adapter",
            description: "Reads the attached AC power adapter.",
            inputSchema: Schema.object(properties: [:]),
            annotations: .readOnly, effect: .read, on: "power adapter")
    ) { tools, reading, _ in try tools.adapter(reading) }

    static let assertions = SystemTool(
        Tool(
            name: assertionsName,
            title: "Power assertions by process",
            description: "Lists the power assertions that keep this Mac or its display awake, by process.",
            inputSchema: Schema.object(properties: [
                "pid": Schema.integer("Only the assertions held by this process id.", range: pidRange),
                "limit": Schema.limit("processes", range: assertionLimitRange, default: defaultAssertionLimit),
                "offset": Schema.offset,
            ]),
            annotations: .readOnly, effect: .read, on: "process")
    ) { try $0.assertions($1, $2) }

    static let events = SystemTool(
        Tool(
            name: eventsName,
            title: "Scheduled power events",
            description: "Lists the scheduled wake, power-on, sleep, shutdown and restart events.",
            inputSchema: Schema.object(properties: [
                "limit": Schema.limit("events", range: eventLimitRange, default: defaultEventLimit),
                "offset": Schema.offset,
            ]),
            annotations: .readOnly, effect: .read, on: "power event")
    ) { try $0.events($1, $2) }
}

extension SystemTools {

    func battery(_ reading: Record) throws -> SystemReply {
        let record = try source.powerSources()
        let names = (record["IOPSGetPowerSourceDescription"]?.arrayValue ?? []).compactMap {
            $0.objectValue?["Name"]?.stringValue
        }
        let sources = record["IOPSGetPowerSourceDescription"]?.arrayValue ?? []
        return SystemReply(
            ToolStandard.withNotices(
                sources.isEmpty ? ["macOS published no battery or UPS."] : [], render(reading, record)),
            objects: names.map { TouchedObject(name: $0) })
    }

    func adapter(_ reading: Record) throws -> SystemReply {
        let adapter = try source.powerAdapter()
        return SystemReply(
            ToolStandard.withNotices(
                adapter == nil
                    ? ["macOS reported no external power adapter: none is attached, or its details could not be read."] : [],
                render(reading, ["IOPSCopyExternalPowerAdapterDetails": adapter.map(Value.object) ?? .null])),
            objects: [])
    }

    func assertions(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let pidFilter = try arguments.optionalIdentifier("pid", in: ToolCatalog.pidRange)
        let page = try arguments.page(
            defaultLimit: ToolCatalog.defaultAssertionLimit, limits: ToolCatalog.assertionLimitRange)
        let result = try source.powerAssertions()
        let rows = result.byProcess.filter { pidFilter == nil || Int($0.key) == pidFilter }
            .sorted { $0.key < $1.key }
            .map { entry -> Record in
                [
                    "pid": .int(Int(entry.key)),
                    Field.processName: source.processName(pid: entry.key).map(Value.string) ?? .null,
                    "assertions": .array(entry.value),
                ]
            }
        var empty = "No process holds a power assertion."
        if let pidFilter, rows.isEmpty {
            guard let name = source.processName(pid: Int32(pidFilter)) else {
                throw ToolError.processNotFound(pid: Int32(pidFilter))
            }
            empty = "\(name) (pid \(pidFilter)) holds no power assertion."
        }
        return paged(
            rows, page: page, things: "processes", notices: arguments.notices, empty: empty,
            object: { row in
                row["pid"]?.intValue.map {
                    TouchedObject(name: row[Field.processName]?.stringValue ?? "pid \($0)", identifier: String($0))
                }
            }
        ) {
            render(reading, [
                "IOPMCopyAssertionsStatus": .object(result.status),
                "IOPMCopyAssertionsByProcess": .array($0.map(Value.object)),
            ])
        }
    }

    func events(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let page = try arguments.page(
            defaultLimit: ToolCatalog.defaultEventLimit, limits: ToolCatalog.eventLimitRange)
        let all = try source.scheduledPowerEvents().map { event -> Value in
            guard var fields = event.objectValue, let pid = fields[Field.schedulingProcess]?.intValue,
                let name = Int32(exactly: pid).flatMap(source.processName(pid:))
            else { return event }
            fields[Field.processName] = .string(name)
            return .object(fields)
        }
        return paged(
            all, page: page, things: "events", notices: arguments.notices,
            empty: "No power event is scheduled. Sleep from inactivity is not a scheduled event.",
            object: { event in
                guard let fields = event.objectValue, let name = fields[Field.processName]?.stringValue else {
                    return nil
                }
                return TouchedObject(name: name, identifier: fields[Field.schedulingProcess]?.intValue.map(String.init))
            }
        ) {
            render(reading, ["IOPMCopyScheduledPowerEvents": .array($0)])
        }
    }
}
