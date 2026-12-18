import Darwin
import Foundation

public struct SystemTools: ToolHandler {
    private let source: any SystemSource
    private let timeout: Duration
    private let processID: Int32
    private let binaryPath: String

    public static let defaultTimeout = Duration.seconds(30)

    public init(
        source: any SystemSource,
        timeout: Duration = SystemTools.defaultTimeout,
        processID: Int32 = ProcessInfo.processInfo.processIdentifier,
        binaryPath: String = SystemTools.launchPath
    ) {
        self.source = source
        self.timeout = timeout
        self.processID = processID
        self.binaryPath = binaryPath
    }

    public func handle(_ parameters: ToolCall) async -> ToolOutput {
        let started = ContinuousClock.now
        let outcome = await Deadline.run(within: timeout) {
            do {
                return Result<SystemReply, any Error>.success(try run(parameters))
            } catch {
                return .failure(error)
            }
        }
        switch outcome {
        case .success(let reply)?:
            return ToolOutput(text: reply.text, objects: reply.objects, count: reply.count)
        case .failure(let error)?:
            return failure(error, tool: parameters.name, since: started)
        case nil:
            return failure(
                ToolError.timedOut(seconds: Int(timeout.components.seconds)),
                tool: parameters.name, since: started)
        }
    }

    private func failure(
        _ error: any Error, tool: String, since started: ContinuousClock.Instant
    ) -> ToolOutput {
        Diagnostics.toolFailed(tool, error: error, since: started)
        return ToolOutput(
            failure: Diagnostics.kind(of: error), text: Self.message(for: error),
            objects: (error as? ToolError)?.objects ?? [])
    }

    static func message(for error: Error) -> String {
        switch error {
        case let error as ToolError:
            return error.message
        case SystemSourceError.callFailed(let function, let code):
            return ToolError.systemFailure(function: function, code: code).message
        case SystemSourceError.unexpectedShape(let function):
            return ToolError.systemFailure(function: function, code: -1).message
        default:
            return ToolError.systemFailure(function: "(unknown)", code: -1).message
        }
    }

    private func run(_ parameters: ToolCall) throws -> SystemReply {
        let reading = source.reading()
        guard let tool = ToolCatalog.all().first(where: { $0.name == parameters.name }) else {
            throw ToolError.unknownTool(parameters.name)
        }
        let taken = (tool.inputSchema.objectValue?["properties"]?.objectValue ?? [:]).keys.sorted()
        if let stray = (parameters.arguments ?? [:]).keys.sorted().first(where: { !taken.contains($0) }) {
            throw ToolError.unknownArgument(name: stray, tool: tool.name, taken: taken)
        }
        let arguments = Arguments(parameters.arguments)

        switch parameters.name {
        case ToolCatalog.statusName: return status(reading)
        case ToolCatalog.overviewName: return try overview(reading)
        case ToolCatalog.processesName: return try processes(reading, arguments)
        case ToolCatalog.processName: return try process(reading, arguments)
        case ToolCatalog.networkName: return try network(reading, arguments)
        case ToolCatalog.volumesName: return try volumes(reading, arguments)
        case ToolCatalog.connectionsName: return try connections(reading, arguments)
        case ToolCatalog.batteryName: return try battery(reading)
        case ToolCatalog.disksName: return try disks(reading, arguments)
        case ToolCatalog.adapterName: return try adapter(reading)
        case ToolCatalog.assertionsName: return try assertions(reading, arguments)
        case ToolCatalog.eventsName: return try events(reading, arguments)
        case ToolCatalog.thermalName: return try thermal(reading)
        default:
            throw ToolError.unknownTool(parameters.name)
        }
    }

    private func render(_ reading: Record, _ fields: Record) -> String {
        NativeFields.json(.object(reading.merging(fields) { current, _ in current }))
    }

    private func paged<Row>(
        _ rows: [Row], page: (limit: Int, offset: Int), things: String, notices: [String],
        object: (Row) -> TouchedObject?, render: ([Row]) -> String
    ) -> SystemReply {
        var shown: [Row] = []
        let text = ToolStandard.page(
            of: rows, limit: page.limit, offset: page.offset, things: things, notices: notices
        ) {
            shown = $0
            return render($0)
        }
        return SystemReply(text, objects: shown.compactMap(object), count: shown.count)
    }

    private func status(_ reading: Record) -> SystemReply {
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

    private func overview(_ reading: Record) throws -> SystemReply {
        SystemReply(render(reading, try source.machine()), objects: [])
    }

    static func name(of row: Record) -> String {
        if let path = row[Field.executablePath]?.stringValue {
            let last = URL(fileURLWithPath: path).lastPathComponent
            if !last.isEmpty { return last }
        }
        return row[Field.shortName]?.stringValue ?? row["pbi_comm"]?.stringValue ?? ""
    }

    static func object(of process: Record) -> TouchedObject? {
        guard let pid = process[Field.pid]?.intValue ?? process["pbi_pid"]?.intValue else { return nil }
        return TouchedObject(name: name(of: process), identifier: String(pid))
    }

    private func cpuTime(_ row: Record) -> Int? {
        guard let user = row[Field.totalUser]?.intValue, let system = row[Field.totalSystem]?.intValue
        else { return nil }
        return user + system
    }

    private func processes(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let sortKey = try arguments.choice(
            "sort_by", among: ToolCatalog.processSortKeys, default: "cpu_time")
        let nameFilter = try arguments.optionalString("name_contains")?.lowercased()
        let userFilter = try arguments.optionalString("user")?.lowercased()
        let parentFilter = try arguments.optionalIdentifier("parent_pid", in: ToolCatalog.pidRange)
        let page = try arguments.page(
            defaultLimit: ToolCatalog.defaultProcessLimit, limits: ToolCatalog.processLimitRange)

        var table = try source.processTable()
        let visible = table.count
        let readable = table.filter { $0[Field.footprint] != nil }.count

        let processNames = Dictionary(
            table.compactMap { row in row[Field.pid]?.intValue.map { ($0, Self.name(of: row)) } },
            uniquingKeysWith: { first, _ in first })
        var owners: [UInt32: String] = [:]
        for index in table.indices {
            let userID = UInt32(truncatingIfNeeded: table[index][Field.userID]?.intValue ?? -1)
            if owners[userID] == nil { owners[userID] = source.userName(userID: userID) ?? "uid \(userID)" }
            table[index][Field.userName] = .string(owners[userID] ?? "")
            table[index][Field.processName] = .string(Self.name(of: table[index]))
            table[index][Field.parentProcessName] =
                table[index][Field.parentPID]?.intValue.flatMap { processNames[$0] }.map(Value.string) ?? .null
        }
        var rows = table.filter { row in
            if let nameFilter,
                !Self.name(of: row).lowercased().contains(nameFilter),
                !(row[Field.shortName]?.stringValue ?? "").lowercased().contains(nameFilter)
            { return false }
            if let userFilter,
                (row[Field.userName]?.stringValue ?? "").lowercased() != userFilter,
                String(row[Field.userID]?.intValue ?? -1) != userFilter
            { return false }
            if let parentFilter, row[Field.parentPID]?.intValue != parentFilter { return false }
            return true
        }
        let matching = rows.count
        rows.sort { precedes($0, $1, by: sortKey) }
        let header: Record = [
            "visible_processes": .int(visible), "processes_with_counters": .int(readable),
            "matching_processes": .int(matching), "sort_by": .string(sortKey),
        ]
        var notices = arguments.notices
        if readable < visible {
            notices.append(Self.withoutCounters(visible - readable, of: visible))
        }
        return paged(
            rows, page: page, things: "processes", notices: notices, object: Self.object(of:)
        ) {
            render(reading, header.merging(["processes": .array($0.map(Value.object))]) { current, _ in current })
        }
    }

    static func withoutCounters(_ count: Int, of total: Int) -> String {
        "\(count) of \(total) processes belong to other users or to the system; macOS gives an ordinary process none of their pti_* and ri_* counters or sockets, so those fields are absent."
    }

    func precedes(_ lhs: Record, _ rhs: Record, by key: String) -> Bool {
        func descending(_ a: Int?, _ b: Int?) -> Bool? {
            switch (a, b) {
            case (nil, nil): return nil
            case (nil, _): return false
            case (_, nil): return true
            case (let a?, let b?): return a == b ? nil : a > b
            }
        }
        let decided: Bool?
        switch key {
        case "memory":
            decided = descending(lhs[Field.footprint]?.intValue, rhs[Field.footprint]?.intValue)
        case "name":
            let order = Self.name(of: lhs).localizedCaseInsensitiveCompare(Self.name(of: rhs))
            decided = order == .orderedSame ? nil : order == .orderedAscending
        case "pid":
            decided = nil
        default:
            decided = descending(cpuTime(lhs), cpuTime(rhs))
        }
        return decided ?? ((lhs[Field.pid]?.intValue ?? 0) < (rhs[Field.pid]?.intValue ?? 0))
    }

    private func process(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let pid = Int32(try arguments.requiredIdentifier("pid", in: ToolCatalog.pidRange))
        let includeArguments = try arguments.bool("include_arguments", default: false)
        let children = try arguments.page(
            defaultLimit: ToolCatalog.defaultChildLimit, limits: ToolCatalog.childLimitRange)
        let characterOffset = try arguments.int(
            "character_offset", default: 0, in: ToolCatalog.offsetRange)
        let maxCharacters = try arguments.int(
            "max_characters", default: ToolCatalog.defaultMaxCharacters,
            in: ToolCatalog.maxCharactersRange)

        guard var detail = try source.processDetail(pid: pid) else {
            throw ToolError.processNotFound(pid: pid)
        }
        let userID = UInt32(truncatingIfNeeded: detail[Field.userID]?.intValue ?? detail["pbi_uid"]?.intValue ?? -1)
        detail[Field.userName] = .string(source.userName(userID: userID) ?? "uid \(userID)")
        let name = Self.name(of: detail)
        detail[Field.processName] = .string(name)
        let parentPID = detail[Field.parentPID]?.intValue ?? detail["pbi_ppid"]?.intValue
        detail[Field.parentProcessName] =
            parentPID.flatMap { source.processName(pid: Int32($0)) }.map(Value.string) ?? .null

        let allChildren = source.childProcessIdentifiers(of: pid).sorted()
        var notices = arguments.notices
        if let position = Notice.page(
            offset: children.offset, count: min(children.limit, max(allChildren.count - children.offset, 0)),
            total: allChildren.count, things: "child pids")
        {
            notices.append(position)
        }
        detail["proc_listchildpids"] = .array(
            allChildren.dropFirst(children.offset).prefix(children.limit).map { child in
                .object([
                    "pid": .int(Int(child)),
                    Field.processName: source.processName(pid: child).map(Value.string) ?? .null,
                ])
            })

        var listing: String?
        if includeArguments {
            listing = try source.arguments(pid: pid).map { Self.argumentListing(ProcessArguments.redact($0)) }
        }
        let text = ToolStandard.fitting(maxCharacters) { size in
            var text = render(reading, detail)
            var shown = notices
            if includeArguments {
                if let listing {
                    let window = ToolStandard.window(
                        of: listing, characterOffset: characterOffset, maxCharacters: size,
                        label: "Arguments")
                    if let position = window.notice { shown.append(position) }
                    text += "\n\nKERN_PROCARGS2 arguments (values that look like secrets are masked, best effort; the environment is never read):\n"
                    text += window.text
                } else {
                    text += "\n\nKERN_PROCARGS2 arguments: not readable for this process."
                }
            }
            return ToolStandard.withNotices(shown, text)
        }
        return SystemReply(text, objects: [TouchedObject(name: name, identifier: String(pid))])
    }

    static func argumentListing(_ arguments: [String]) -> String {
        arguments.enumerated().map { index, argument in
            let oneLine = argument.split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                .joined(separator: " ")
            return "[\(index)] \(oneLine)"
        }.joined(separator: "\n")
    }

    static func namePrecedes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: .numeric) == .orderedAscending
    }

    private func network(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let includeInactive = try arguments.bool("include_inactive", default: false)
        let page = try arguments.page(
            defaultLimit: ToolCatalog.defaultInterfaceLimit, limits: ToolCatalog.interfaceLimitRange)
        let all = try source.networkInterfaces()
        let shown = all.filter { interface in
            if includeInactive { return true }
            let flags = interface[Field.interfaceFlags]?.intValue ?? 0
            let data = interface[Field.interfaceData]?.objectValue ?? [:]
            let traffic = (data[Field.inputBytes]?.intValue ?? 0) + (data[Field.outputBytes]?.intValue ?? 0)
            let addressed = !(interface[Field.interfaceAddresses]?.arrayValue ?? []).isEmpty
            return flags & Int(IFF_UP) != 0 && (addressed || traffic != 0)
        }.sorted {
            Self.namePrecedes(
                $0[Field.interfaceName]?.stringValue ?? "", $1[Field.interfaceName]?.stringValue ?? "")
        }
        var notices = arguments.notices
        if all.count > shown.count {
            notices.append(
                Notice.notShown(
                    count: all.count - shown.count, things: "interfaces", pass: "include_inactive=true"))
        }
        return paged(
            shown, page: page, things: "interfaces", notices: notices,
            object: { $0[Field.interfaceName]?.stringValue.map { TouchedObject(name: $0) } }
        ) {
            render(reading, ["interfaces": .array($0.map(Value.object))])
        }
    }

    private static let virtualFileSystems: Set<String> = ["devfs", "autofs", "nullfs", "devicefs"]

    static func isSystemVolume(_ volume: Record) -> Bool {
        if virtualFileSystems.contains(volume[Field.fileSystemType]?.stringValue ?? "") { return true }
        let mount = volume[Field.mountPoint]?.stringValue ?? ""
        return mount.hasPrefix("/System/Volumes/") && mount != "/System/Volumes/Data"
    }

    private func volumes(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let includeHidden = try arguments.bool("include_hidden", default: false)
        let page = try arguments.page(
            defaultLimit: ToolCatalog.defaultVolumeLimit, limits: ToolCatalog.volumeLimitRange)
        let all = try source.volumes()
        let shown = (includeHidden ? all : all.filter { !Self.isSystemVolume($0) })
            .sorted {
                Self.namePrecedes(
                    $0[Field.mountPoint]?.stringValue ?? "", $1[Field.mountPoint]?.stringValue ?? "")
            }
        var notices = arguments.notices
        if all.count > shown.count {
            notices.append(
                Notice.notShown(
                    count: all.count - shown.count, things: "volumes", pass: "include_hidden=true"))
        }
        return paged(
            shown, page: page, things: "volumes", notices: notices,
            object: { $0[Field.mountPoint]?.stringValue.map { TouchedObject(name: $0) } }
        ) {
            render(reading, ["volumes": .array($0.map(Value.object))])
        }
    }

    private func connections(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let state = try arguments.choice(
            "state", among: ToolCatalog.socketStates, default: "listening")
        let transport = try arguments.choice(
            "protocol", among: ToolCatalog.socketProtocols, default: "all")
        let pidFilter = try arguments.optionalIdentifier("pid", in: ToolCatalog.pidRange)
        let portFilter = try arguments.optionalIdentifier("port", in: ToolCatalog.portRange)
        let page = try arguments.page(
            defaultLimit: ToolCatalog.defaultConnectionLimit, limits: ToolCatalog.connectionLimitRange)

        let processes = try source.processTable()
        let readable = processes.filter { $0[Field.footprint] != nil }.count
        let header: Record = [
            "visible_processes": .int(processes.count), "processes_with_counters": .int(readable),
        ]

        func port(_ socket: Record, _ key: String) -> Int { socket[key]?.intValue ?? 0 }
        let names = Dictionary(
            processes.compactMap { row in row[Field.pid]?.intValue.map { ($0, Self.name(of: row)) } },
            uniquingKeysWith: { first, _ in first })
        let every = try source.sockets(pid: pidFilter.map { Int32($0) }).filter { socket in
            let protocolNumber = socket[Field.socketProtocol]?.intValue ?? 0
            if transport == "tcp" && protocolNumber != Int(IPPROTO_TCP) { return false }
            if transport == "udp" && protocolNumber != Int(IPPROTO_UDP) { return false }
            if let portFilter,
                port(socket, Field.localPort) != portFilter && port(socket, Field.remotePort) != portFilter
            { return false }
            return true
        }
        let matching = every.filter { socket in
            let tcpState = socket[Field.tcpState]?.intValue
            switch state {
            case "listening":
                if let tcpState { return tcpState == Int(TSI_S_LISTEN) }
                return port(socket, Field.localPort) != 0 && port(socket, Field.remotePort) == 0
            case "established":
                return tcpState == Int(TSI_S_ESTABLISHED)
            default:
                return true
            }
        }.sorted { lhs, rhs in
            func key(_ socket: Record) -> (Int, Int, Int, String, Int, String) {
                (
                    port(socket, Field.localPort), socket[Field.socketOwner]?.intValue ?? 0,
                    socket[Field.socketProtocol]?.intValue ?? 0, socket["insi_laddr"]?.stringValue ?? "",
                    port(socket, Field.remotePort), socket["insi_faddr"]?.stringValue ?? ""
                )
            }
            return key(lhs) < key(rhs)
        }.map { socket -> Record in
            var row = socket
            row[Field.processName] = socket[Field.socketOwner]?.intValue.flatMap { names[$0] }.map(Value.string) ?? .null
            return row
        }
        var notices = arguments.notices
        if readable < processes.count {
            notices.append(Self.withoutCounters(processes.count - readable, of: processes.count))
        }
        if every.count > matching.count {
            notices.append(
                Notice.notShown(count: every.count - matching.count, things: "sockets", pass: "state=all"))
        }
        var reply = paged(
            matching, page: page, things: "sockets", notices: notices,
            object: { socket in
                socket[Field.socketOwner]?.intValue.map {
                    TouchedObject(name: names[$0] ?? "pid \($0)", identifier: String($0))
                }
            }
        ) {
            render(reading, header.merging(["sockets": .array($0.map(Value.object))]) { current, _ in current })
        }
        var seen = Set<String>()
        reply.objects = reply.objects.filter { seen.insert($0.identifier ?? $0.name).inserted }
        return reply
    }

    private func battery(_ reading: Record) throws -> SystemReply {
        let record = try source.powerSources()
        let names = (record["IOPSGetPowerSourceDescription"]?.arrayValue ?? []).compactMap {
            $0.objectValue?["Name"]?.stringValue
        }
        return SystemReply(render(reading, record), objects: names.map { TouchedObject(name: $0) })
    }

    private func adapter(_ reading: Record) throws -> SystemReply {
        SystemReply(
            render(reading, ["IOPSCopyExternalPowerAdapterDetails": try source.powerAdapter().map(Value.object) ?? .null]),
            objects: [])
    }

    private func thermal(_ reading: Record) throws -> SystemReply {
        SystemReply(render(reading, try source.thermal()), objects: [])
    }

    private func disks(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let page = try arguments.page(
            defaultLimit: ToolCatalog.defaultDiskLimit, limits: ToolCatalog.diskLimitRange)
        let devices = try source.disks().sorted {
            let lhs = $0[Field.busName]?.stringValue ?? ""
            let rhs = $1[Field.busName]?.stringValue ?? ""
            return lhs == rhs
                ? ($0["IORegistryEntryGetRegistryEntryID"]?.intValue ?? 0)
                    < ($1["IORegistryEntryGetRegistryEntryID"]?.intValue ?? 0)
                : Self.namePrecedes(lhs, rhs)
        }
        return paged(
            devices, page: page, things: "storage drivers", notices: arguments.notices,
            object: { $0[Field.busName]?.stringValue.map { TouchedObject(name: $0) } }
        ) {
            render(reading, ["drivers": .array($0.map(Value.object))])
        }
    }

    private func assertions(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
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
        return paged(
            rows, page: page, things: "processes", notices: arguments.notices,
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

    private func events(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let page = try arguments.page(
            defaultLimit: ToolCatalog.defaultEventLimit, limits: ToolCatalog.eventLimitRange)
        let all = try source.scheduledPowerEvents()
        return paged(
            all, page: page, things: "events", notices: arguments.notices, object: { _ in nil }
        ) {
            render(reading, ["IOPMCopyScheduledPowerEvents": .array($0)])
        }
    }

    public static var launchPath: String {
        CommandLine.arguments.first.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            ?? "(unknown)"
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
