import Foundation

public struct SystemTools: ToolHandler {
    let source: any SystemSource
    private let timeout: Duration
    let processID: Int32
    let binaryPath: String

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
        case SystemSourceError.unexpectedShape(let function), SystemSourceError.notPublished(let function):
            return ToolError.systemFailure(function: function, code: -1).message
        default:
            return ToolError.systemFailure(function: "(unknown)", code: -1).message
        }
    }

    private func run(_ parameters: ToolCall) throws -> SystemReply {
        let reading = source.reading()
        guard let entry = ToolCatalog.tools.first(where: { $0.tool.name == parameters.name }) else {
            throw ToolError.unknownTool(parameters.name)
        }
        let taken = (entry.tool.inputSchema.objectValue?["properties"]?.objectValue ?? [:]).keys.sorted()
        if let stray = (parameters.arguments ?? [:]).keys.sorted().first(where: { !taken.contains($0) }) {
            throw ToolError.unknownArgument(name: stray, tool: entry.tool.name, taken: taken)
        }
        return try entry.run(self, reading, Arguments(parameters.arguments))
    }

    func render(_ reading: Record, _ fields: Record) -> String {
        NativeFields.json(.object(FieldGuide.explaining(reading.merging(fields) { current, _ in current })))
    }

    func paged<Row>(
        _ rows: [Row], page: (limit: Int, offset: Int), things: String, notices: [String],
        empty: String, object: (Row) -> TouchedObject?, render: ([Row]) -> String
    ) -> SystemReply {
        var shown: [Row] = []
        let text = ToolStandard.page(
            of: rows, limit: page.limit, offset: page.offset, things: things,
            notices: notices + (rows.isEmpty ? [empty] : [])
        ) {
            shown = $0
            return render($0)
        }
        return SystemReply(text, objects: shown.compactMap(object), count: shown.count)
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

    static func withoutCounters(_ count: Int, of total: Int) -> String {
        "\(count) of \(total) processes belong to other users or to the system; macOS gives an ordinary process none of their pti_* and ri_* counters or sockets, so those fields are absent."
    }

    func unreadable(_ what: String, of process: Record, pid: Int) -> String {
        let subject = "macOS did not let this server read \(what) of \(Self.name(of: process)) (pid \(pid)), owned by \(ownerName(of: process))"
        return userID(of: process) == source.ownUserID()
            ? "\(subject): it may be exiting."
            : "\(subject): it gives them only for processes of the same user."
    }

    static func criteria(_ given: KeyValuePairs<String, String?>) -> String {
        given.compactMap { name, value in value.map { "\(name)=\(ToolStandard.echo($0))" } }
            .joined(separator: ", ")
    }

    private func userID(of process: Record) -> UInt32 {
        UInt32(truncatingIfNeeded: process[Field.userID]?.intValue ?? process["pbi_uid"]?.intValue ?? -1)
    }

    func ownerName(of process: Record) -> String {
        let userID = userID(of: process)
        return source.userName(userID: userID) ?? "uid \(userID)"
    }

    static func namePrecedes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: .numeric) == .orderedAscending
    }

    public static var launchPath: String {
        CommandLine.arguments.first.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            ?? "(unknown)"
    }
}
