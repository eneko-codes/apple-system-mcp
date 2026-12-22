import Foundation
import Security

extension ToolCatalog {

    public static let processesName = "system_list_processes"
    public static let processName = "system_get_process"
    public static let processArgumentsName = "system_get_process_arguments"
    public static let processSignatureName = "system_get_process_signature"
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
            description: "Reads one process in detail, with its child processes.",
            inputSchema: Schema.object(
                properties: [
                    "pid": Schema.integer("Process id.", range: pidRange),
                    "limit": Schema.limit("child pids", range: childLimitRange, default: defaultChildLimit),
                    "offset": Schema.integer(
                        "Number of child pids to skip.",
                        range: offsetRange, default: 0),
                ], required: ["pid"]),
            annotations: .readOnly, effect: .read, on: "process")
    ) { try $0.process($1, $2) }

    static let processArguments = SystemTool(
        Tool(
            name: processArgumentsName,
            title: "Command-line arguments of one process",
            description: "Reads the command-line arguments of one process, with likely secrets masked.",
            inputSchema: Schema.object(
                properties: [
                    "pid": Schema.integer("Process id.", range: pidRange),
                    "character_offset": Schema.integer(
                        "Characters of the argument listing to skip.",
                        range: offsetRange, default: 0),
                    "max_characters": Schema.integer(
                        "Characters of the argument listing to read.",
                        range: maxCharactersRange, default: defaultMaxCharacters),
                ], required: ["pid"]),
            annotations: .readOnly, effect: .read, on: "process")
    ) { try $0.processArguments($1, $2) }

    static let processSignature = SystemTool(
        Tool(
            name: processSignatureName,
            title: "Code signature of one process",
            description: "Reads who signed the program that one process runs.",
            inputSchema: Schema.object(
                properties: ["pid": Schema.integer("Process id.", range: pidRange)], required: ["pid"]),
            annotations: .readOnly, effect: .read, on: "process")
    ) { try $0.processSignature($1, $2) }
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
        if let parentFilter, rows.isEmpty, processNames[parentFilter] == nil {
            throw ToolError.processNotFound(pid: Int32(parentFilter))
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
            rows, page: page, things: "processes", notices: notices,
            empty: "None of the \(visible) processes matches "
                + Self.criteria([
                    "name_contains": nameFilter, "user": userFilter, "parent_pid": parentFilter.map(String.init),
                ]) + ".",
            object: Self.object(of:)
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
        let children = try arguments.page(
            defaultLimit: ToolCatalog.defaultChildLimit, limits: ToolCatalog.childLimitRange)

        guard var detail = try source.processDetail(pid: pid) else {
            throw ToolError.processNotFound(pid: pid)
        }
        let owner = ownerName(of: detail)
        detail[Field.userName] = .string(owner)
        let name = Self.name(of: detail)
        detail[Field.processName] = .string(name)
        let parentPID = detail[Field.parentPID]?.intValue ?? detail["pbi_ppid"]?.intValue
        detail[Field.parentProcessName] =
            parentPID.flatMap { source.processName(pid: Int32($0)) }.map(Value.string) ?? .null

        let allChildren = try source.childProcessIdentifiers(of: pid).sorted()
        var notices = arguments.notices
        if detail[Field.footprint] == nil {
            notices.append(
                unreadable(
                    "the working directory, open descriptors and pbi_*, pti_* and ri_* fields",
                    of: detail, pid: Int(pid)))
        }
        let text = ToolStandard.page(
            of: allChildren, limit: children.limit, offset: children.offset, things: "child pids",
            notices: notices
        ) { page in
            render(reading, detail.merging([
                "proc_listchildpids": .array(
                    page.map { child in
                        .object([
                            "pid": .int(Int(child)),
                            Field.processName: source.processName(pid: child).map(Value.string) ?? .null,
                        ])
                    })
            ]) { current, _ in current })
        }
        return SystemReply(text, objects: [TouchedObject(name: name, identifier: String(pid))])
    }

    func processArguments(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let pid = Int32(try arguments.requiredIdentifier("pid", in: ToolCatalog.pidRange))
        let characterOffset = try arguments.int(
            "character_offset", default: 0, in: ToolCatalog.offsetRange)
        let maxCharacters = try arguments.int(
            "max_characters", default: ToolCatalog.defaultMaxCharacters,
            in: ToolCatalog.maxCharactersRange)

        guard let detail = try source.processDetail(pid: pid) else {
            throw ToolError.processNotFound(pid: pid)
        }
        let name = Self.name(of: detail)
        let owner = ownerName(of: detail)
        guard let list = try source.arguments(pid: pid) else {
            guard let now = try source.processDetail(pid: pid) else {
                throw ToolError.processNotFound(pid: pid)
            }
            throw ToolError.argumentsUnreadable(
                pid: pid, name: name, reason: unreadable("the arguments", of: now, pid: Int(pid)))
        }
        let header = render(reading, [
            "pid": .int(Int(pid)), Field.processName: .string(name), Field.userName: .string(owner),
            "argument_count": .int(list.count),
        ])
        let listing = Self.argumentListing(ProcessArguments.redact(list))
        let text = ToolStandard.fitting(maxCharacters) { size in
            let window = ToolStandard.window(
                of: listing, characterOffset: characterOffset, maxCharacters: size, label: "Arguments")
            return ToolStandard.withNotices(
                arguments.notices + [window.notice].compactMap { $0 },
                header
                    + "\n\nArguments (values that look like secrets read \(ProcessArguments.redacted); a secret in an unusual form may still show):\n"
                    + window.text)
        }
        return SystemReply(text, objects: [TouchedObject(name: name, identifier: String(pid))])
    }

    func processSignature(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let pid = Int32(try arguments.requiredIdentifier("pid", in: ToolCatalog.pidRange))
        guard let detail = try source.processDetail(pid: pid) else { throw ToolError.processNotFound(pid: pid) }
        let name = Self.name(of: detail)
        let signature: Record
        do {
            signature = try source.signature(pid: pid)
        } catch SystemSourceError.callFailed(let function, let code) {
            guard try source.processDetail(pid: pid) != nil else { throw ToolError.processNotFound(pid: pid) }
            throw ToolError.signatureUnreadable(pid: pid, name: name, function: function, code: code)
        }
        let text = ToolStandard.withNotices(Self.signatureNotices(signature), render(reading, signature.merging([
            "pid": .int(Int(pid)), Field.processName: .string(name), Field.userName: .string(ownerName(of: detail)),
            Field.executablePath: detail[Field.executablePath] ?? .null,
        ]) { current, _ in current }))
        return SystemReply(text, objects: [TouchedObject(name: name, identifier: String(pid))])
    }

    private static func signatureNotices(_ signature: Record) -> [String] {
        func reason(_ code: Int) -> String {
            FieldGuide.securityMessage(code, success: "") ?? "error code \(code)"
        }
        let information = signature[SignatureCheck.information]?.objectValue ?? [:]
        guard information[kSecCodeInfoIdentifier as String] != nil else {
            return [
                "The program's file on disk is not signed. If it was replaced after the program started, this says nothing about the running program."
            ]
        }
        if let code = signature[SignatureCheck.running]?.intValue, code != 0 {
            return [
                "macOS does not confirm this signature for the running program (\(reason(code))). The identifier, team and flags come from the file now on disk, which may not be the program that is running."
            ]
        }
        let issued = signature[SignatureCheck.appleIssued]?.intValue ?? 0
        if issued == Int(errSecCSReqFailed) {
            return ["No certificate issued by Apple backs this signature: the identifier and team are only what the signer wrote."]
        }
        if issued != 0 { return ["Whether Apple issued the certificate could not be checked (\(reason(issued)))."] }
        let team = signature[SignatureCheck.team]?.intValue ?? 0
        return team == 0 ? [] : ["The certificate does not confirm the team: the team is only what the signer wrote."]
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
