import Foundation
import Synchronization

@testable import SystemMCPCore

final class FakeSystemSource: SystemSource {
    struct State {
        var processes: [Record] = []
        var processTableError: Error?
        var details: [Int32: Record] = [:]
        var children: [Int32: [Int32]] = [:]
        var argumentsByPID: [Int32: [String]] = [:]
        var userNames: [UInt32: String] = [501: "user", 0: "root"]
        var machine: Record = ["kern.osproductversion": "99.0"]
        var machineError: Error?
        var interfaces: [Record] = []
        var volumes: [Record] = []
        var sockets: [Record] = []
        var blockProcessTable: DispatchSemaphore?
        var powerSources: Record = ["IOPSGetPowerSourceDescription": []]
        var adapter: Record?
        var assertionStatus: Record = [:]
        var assertionsByProcess: [Int32: [Value]] = [:]
        var events: [Value] = []
        var thermal: Record = [:]
        var disks: [Record] = []
        var networkStore: [String: Record] = [:]
        var proxies: Value = .object([:])
        var signatures: [Int32: Record] = [:]
    }

    let state = Mutex(State())

    init(configure: (inout State) -> Void = { _ in }) {
        state.withLock { configure(&$0) }
    }

    func reading() -> Record {
        [
            "timestamp": .string("2026-01-02T03:04:05+00:00"), "mach_continuous_time": .int(1000),
            "mach_timebase_info": .object(["numer": .int(125), "denom": .int(3)]),
        ]
    }

    func processTable() throws -> [Record] {
        state.withLock { $0.blockProcessTable }?.wait()
        return try state.withLock {
            if let error = $0.processTableError { throw error }
            return $0.processes
        }
    }

    func processDetail(pid: Int32) throws -> Record? { state.withLock { $0.details[pid] } }
    func childProcessIdentifiers(of pid: Int32) throws -> [Int32] { state.withLock { $0.children[pid] ?? [] } }
    func arguments(pid: Int32) throws -> [String]? { state.withLock { $0.argumentsByPID[pid] } }
    func userName(userID: UInt32) -> String? { state.withLock { $0.userNames[userID] } }
    func ownUserID() -> UInt32 { 501 }
    func processName(pid: Int32) -> String? {
        state.withLock { state in
            let row = state.processes.first { $0[Field.pid]?.intValue == Int(pid) } ?? state.details[pid]
            return row.map(SystemTools.name(of:))
        }
    }

    func machine() throws -> Record {
        try state.withLock {
            if let error = $0.machineError { throw error }
            return $0.machine
        }
    }

    func networkInterfaces() throws -> [Record] { state.withLock { $0.interfaces } }
    func volumes() throws -> [Record] { state.withLock { $0.volumes } }
    func sockets(pid: Int32?) throws -> [Record] {
        state.withLock { $0.sockets.filter { pid == nil || $0[Field.socketOwner]?.intValue == Int(pid!) } }
    }

    func powerSources() throws -> Record { state.withLock { $0.powerSources } }
    func powerAdapter() throws -> Record? { state.withLock { $0.adapter } }
    func powerAssertions() throws -> (status: Record, byProcess: [Int32: [Value]]) {
        state.withLock { ($0.assertionStatus, $0.assertionsByProcess) }
    }
    func scheduledPowerEvents() throws -> [Value] { state.withLock { $0.events } }
    func thermal() throws -> Record { state.withLock { $0.thermal } }
    func disks() throws -> [Record] { state.withLock { $0.disks } }
    func networkConfiguration() throws -> (store: [String: Record], proxies: Value) {
        state.withLock { ($0.networkStore, $0.proxies) }
    }
    func signature(pid: Int32) throws -> Record {
        try state.withLock {
            guard let signature = $0.signatures[pid] else {
                throw SystemSourceError.callFailed(function: "SecCodeCopyGuestWithAttributes", code: -67065)
            }
            return signature
        }
    }
}

enum Sample {
    static func process(
        pid: Int, name: String, parent: Int = 1, user: Int = 501, cpuTicks: Int? = 1000,
        footprint: Int? = 100 << 20
    ) -> Record {
        var record: Record = [
            Field.pid: .int(pid), Field.parentPID: .int(parent), Field.userID: .int(user),
            Field.shortName: .string(String(name.prefix(15))),
            Field.executablePath: .string("/Applications/\(name).app/Contents/MacOS/\(name)"),
        ]
        if let cpuTicks {
            record[Field.totalUser] = .int(cpuTicks)
            record[Field.totalSystem] = .int(cpuTicks / 2)
        }
        if let footprint { record[Field.footprint] = .int(footprint) }
        return record
    }

    static func volume(_ mountPoint: String, flags: Int32 = MNT_LOCAL) -> Record {
        [
            Field.mountPoint: .string(mountPoint), Field.mountFlags: .int(Int(flags)),
            "f_fstypename": "apfs",
            "f_mntfromname": .string("/dev/disk-test"), "f_bsize": .int(4096),
            "f_blocks": .int(1_000_000), "f_bavail": .int(250_000),
        ]
    }

    static func socket(
        pid: Int, port: Int, tcpState: Int? = 1, protocolNumber: Int = 6, remote: Int = 0
    ) -> Record {
        var record: Record = [
            Field.socketOwner: .int(pid), Field.socketProtocol: .int(protocolNumber),
            Field.localPort: .int(port), Field.remotePort: .int(remote),
            "insi_laddr": .string("127.0.0.1"),
            "insi_faddr": .string(remote == 0 ? "0.0.0.0" : "10.0.0.2"),
        ]
        if let tcpState { record[Field.tcpState] = .int(tcpState) }
        return record
    }

    static func interface(
        _ name: String, up: Bool = true, addresses: [String] = ["192.0.2.1"], received: Int = 100
    ) -> Record {
        [
            Field.interfaceName: .string(name), Field.interfaceFlags: .int(up ? 1 : 0),
            Field.interfaceAddresses: .array(addresses.map(Value.string)),
            Field.interfaceData: .object([
                Field.inputBytes: .int(received), Field.outputBytes: .int(received / 2),
            ]),
        ]
    }
}

let invented = (processID: Int32(4242), binaryPath: "/Users/user/invented/apple-system-mcp")

struct ToolResult {
    var text: String
    var isError: Bool
    var objects: [TouchedObject] = []
    var count = 0
    var failure: String?

    var json: Record {
        let body = text.range(of: "\n\n").map { String(text[$0.upperBound...]) } ?? text
        let start = text.hasPrefix("{") ? text : body
        let first = start.components(separatedBy: "\n\n").first ?? start
        guard let data = first.data(using: .utf8),
            let value = try? JSONDecoder().decode(Value.self, from: data)
        else { return [:] }
        return value.objectValue ?? [:]
    }
}

func call(
    _ tool: String, _ arguments: [String: Value] = [:], source: FakeSystemSource,
    timeout: Duration = SystemTools.defaultTimeout
) async -> ToolResult {
    let tools = SystemTools(
        source: source, timeout: timeout, processID: invented.processID,
        binaryPath: invented.binaryPath)
    let result = await tools.handle(ToolCall(name: tool, arguments: arguments))
    return ToolResult(
        text: result.text, isError: result.isError, objects: result.objects, count: result.count,
        failure: result.failure)
}
