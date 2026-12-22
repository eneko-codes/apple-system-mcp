import Foundation

extension ToolCatalog {

    public static let processesName = "system_list_processes"
    public static let processName = "system_get_process"
    public static let processLimitRange = 1...60
    public static let defaultProcessLimit = 25
    public static let childLimitRange = 1...400
    public static let defaultChildLimit = 100
    public static let maxCharactersRange = 1...(ToolStandard.longestResult / 2)
    public static let defaultMaxCharacters = ToolStandard.usualPage
    public static let processSortKeys = ["cpu_time", "memory", "name", "pid"]

    static let processes = SystemTool(
        Tool(
            name: processesName,
            title: "List processes with counters",
            description: "Lists running processes with their owners, paths and raw CPU and memory counters.",
            inputSchema: Schema.object(properties: [
                "sort_by": Schema.choice(
                    "What to order the processes by.",
                    processSortKeys, default: "cpu_time"),
                "name_contains": Schema.string("Only processes whose name contains this text."),
                "user": Schema.string("Only processes owned by this user name, or by this numeric uid."),
                "parent_pid": Schema.integer("Only the direct children of this process id.", range: pidRange),
                "limit": Schema.limit("processes", range: processLimitRange, default: defaultProcessLimit),
                "offset": Schema.offset,
            ]),
            annotations: .readOnly, effect: .read, on: "process")
    ) { try $0.processes($1, $2) }

    static let process = SystemTool(
        Tool(
            name: processName,
            title: "Inspect one process",
            description: "Reads one process by pid: its fields, path, working directory, open descriptors, child processes and, on request, its command-line arguments.",
            inputSchema: Schema.object(
                properties: [
                    "pid": Schema.integer("Process id.", range: pidRange),
                    "include_arguments": Schema.boolean(
                        "Also return the command-line arguments.",
                        default: false),
                    "limit": Schema.limit("child pids", range: childLimitRange, default: defaultChildLimit),
                    "offset": Schema.integer(
                        "Number of child pids to skip.",
                        range: offsetRange, default: 0),
                    "character_offset": Schema.integer(
                        "Characters of the argument listing to skip.",
                        range: offsetRange, default: 0),
                    "max_characters": Schema.integer(
                        "Characters of the argument listing to return.",
                        range: maxCharactersRange, default: defaultMaxCharacters),
                ], required: ["pid"]),
            annotations: .readOnly, effect: .read, on: "process")
    ) { try $0.process($1, $2) }
}

extension SystemTools {

    func cpuTime(_ row: Record) -> Int? {
        guard let user = row[Field.totalUser]?.intValue, let system = row[Field.totalSystem]?.intValue
        else { return nil }
        return user + system
    }

    func processes(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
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

    func process(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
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
}
