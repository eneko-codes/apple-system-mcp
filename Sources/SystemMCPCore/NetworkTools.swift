import Darwin
import Foundation

extension ToolCatalog {

    public static let networkName = "system_list_network"
    public static let connectionsName = "system_list_connections"
    public static let portRange = 1...65_535
    public static let interfaceLimitRange = 1...30
    public static let defaultInterfaceLimit = 8
    public static let connectionLimitRange = 1...60
    public static let defaultConnectionLimit = 25
    public static let socketStates = ["listening", "established", "all"]
    public static let socketProtocols = ["tcp", "udp", "all"]

    static let network = SystemTool(
        Tool(
            name: networkName,
            title: "Network interfaces and counters",
            description: "Lists network interfaces with their addresses and cumulative traffic counters.",
            inputSchema: Schema.object(properties: [
                "include_inactive": Schema.boolean(
                    "Also list interfaces that are down or idle.",
                    default: false),
                "limit": Schema.limit("interfaces", range: interfaceLimitRange, default: defaultInterfaceLimit),
                "offset": Schema.offset,
            ]),
            annotations: .readOnly, effect: .read, on: "network interface")
    ) { try $0.network($1, $2) }

    static let connections = SystemTool(
        Tool(
            name: connectionsName,
            title: "Open TCP and UDP sockets by process",
            description: "Lists open TCP and UDP sockets with the process that owns each.",
            inputSchema: Schema.object(properties: [
                "state": Schema.choice(
                    "Which sockets to list: waiting for traffic, TCP connections in use, or all.",
                    socketStates, default: "listening"),
                "protocol": Schema.choice("Transport protocol to list.", socketProtocols, default: "all"),
                "pid": Schema.integer("Only the sockets of this process id.", range: pidRange),
                "port": Schema.integer("Only sockets whose local or remote port is this.", range: portRange),
                "limit": Schema.limit("sockets", range: connectionLimitRange, default: defaultConnectionLimit),
                "offset": Schema.offset,
            ]),
            annotations: .readOnly, effect: .read, on: "socket")
    ) { try $0.connections($1, $2) }
}

extension SystemTools {

    func network(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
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
            empty: includeInactive
                ? "macOS reported no network interface." : "No interface is up with an address or traffic.",
            object: { $0[Field.interfaceName]?.stringValue.map { TouchedObject(name: $0) } }
        ) {
            render(reading, ["interfaces": .array($0.map(Value.object))])
        }
    }

    func connections(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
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
        let asked = pidFilter.flatMap { pid in processes.first { $0[Field.pid]?.intValue == pid } }
        if let pidFilter, asked == nil { throw ToolError.processNotFound(pid: Int32(pidFilter)) }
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
        if let asked, let pidFilter {
            if asked[Field.footprint] == nil {
                notices.append(
                    Self.unreadable(
                        "the sockets", of: "\(Self.name(of: asked)) (pid \(pidFilter))",
                        ownedBy: ownerName(of: asked)))
            }
        } else if readable < processes.count {
            notices.append(Self.withoutCounters(processes.count - readable, of: processes.count))
        }
        if every.count > matching.count {
            notices.append(
                Notice.notShown(count: every.count - matching.count, things: "sockets", pass: "state=all"))
        }
        var reply = paged(
            matching, page: page, things: "sockets", notices: notices,
            empty: "No socket matches "
                + Self.criteria([
                    "state": state, "protocol": transport, "pid": pidFilter.map(String.init),
                    "port": portFilter.map(String.init),
                ]) + ".",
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
}
