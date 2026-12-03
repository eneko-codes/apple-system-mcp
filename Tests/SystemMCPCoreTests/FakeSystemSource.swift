import Foundation
import Synchronization

@testable import SystemMCPCore

/// An in-memory machine. Readings are scripted: each call to a snapshot method hands out
/// the next one in the queue and repeats the last, so a two-reading tool sees a "before"
/// and an "after" that the test chose. Every process, path and address in here is invented.
final class FakeSystemSource: SystemSource {

    struct State {
        var processSnapshots: [ProcessSnapshot] = []
        var processSnapshotError: Error?
        var details: [Int32: [ProcessDetail?]] = [:]
        var argumentsByPID: [Int32: [String]] = [:]
        var userNames: [UInt32: String] = [501: "user", 0: "root"]
        var coreTicks: [[CoreTicks]] = []
        var coreTicksError: Error?
        var kernelError: Error?
        var memory = FakeSystemSource.sampleMemory
        var pressure: MemoryPressure = .normal
        var swap = SwapUsage(totalBytes: 4 << 30, usedBytes: 1 << 30, isEncrypted: true)
        var hardware = HardwareInfo(
            chip: "Test Chip", logicalCores: 8,
            coreGroups: [CoreGroup(name: "Performance", count: 4), CoreGroup(name: "Efficiency", count: 4)],
            memoryBytes: 16 << 30)
        var kernel = KernelInfo(
            osVersion: "99.0", build: "TEST1", bootTime: Date(timeIntervalSince1970: 1_000_000))
        var load: LoadAverage? = LoadAverage(oneMinute: 1.5, fiveMinutes: 2.5, fifteenMinutes: 3.5)
        var networkSnapshots: [NetworkSnapshot] = []
        var volumes: [Volume] = []
        var sockets: [SocketRecord] = []
        var clock: UInt64 = 0
        /// When set, `processSnapshot` blocks its calling thread until the test signals it:
        /// a stand-in for a kernel call that does not return.
        var blockProcessSnapshot: DispatchSemaphore?
        var power = PowerStatus(providing: nil, sources: [])
        var powerError: Error?
        var diskSnapshots: [DiskSnapshot] = []
    }

    let state = Mutex(State())
    /// How far the monotonic clock moves each time it is read.
    static let tickNanoseconds: UInt64 = 500_000_000

    init(configure: (inout State) -> Void = { _ in }) {
        state.withLock { configure(&$0) }
    }

    static let sampleMemory = MemorySnapshot(
        pageSize: 16384, totalBytes: 16 << 30, freePages: 5000, wiredPages: 100, compressedPages: 50,
        purgeablePages: 200, speculativePages: 1000, fileBackedPages: 3000, anonymousPages: 1000, swapIns: 7, swapOuts: 9)

    private static func next<Element>(_ queue: inout [Element]) -> Element? {
        guard let first = queue.first else { return nil }
        if queue.count > 1 { queue.removeFirst() }
        return first
    }

    // MARK: SystemSource

    func uptimeNanoseconds() -> UInt64 {
        state.withLock {
            let reading = $0.clock
            $0.clock += Self.tickNanoseconds
            return reading
        }
    }

    func processSnapshot() throws -> ProcessSnapshot {
        // Waited on outside the lock so the test can still reach the state.
        state.withLock { $0.blockProcessSnapshot }?.wait()
        return try state.withLock {
            if let error = $0.processSnapshotError { throw error }
            return Self.next(&$0.processSnapshots)
        } ?? ProcessSnapshot(takenAtNanoseconds: 0, records: [:])
    }

    func processDetail(pid: Int32) throws -> ProcessDetail? {
        state.withLock { state in
            guard var queue = state.details[pid] else { return nil }
            let reading = Self.next(&queue) ?? nil
            state.details[pid] = queue
            return reading
        }
    }

    /// The identity of the next detail reading, without using it up.
    func processIdentity(pid: Int32) -> ProcessIdentity? {
        state.withLock { ($0.details[pid]?.first ?? nil)?.record.identity }
    }

    func arguments(pid: Int32) throws -> [String]? {
        state.withLock { $0.argumentsByPID[pid] }
    }

    func userName(userID: UInt32) -> String? {
        state.withLock { $0.userNames[userID] }
    }

    func coreTicks() throws -> [CoreTicks] {
        try state.withLock { state in
            if let error = state.coreTicksError { throw error }
            return Self.next(&state.coreTicks) ?? []
        }
    }

    func memory() throws -> MemorySnapshot { state.withLock { $0.memory } }
    func memoryPressure() throws -> MemoryPressure { state.withLock { $0.pressure } }
    func swap() throws -> SwapUsage { state.withLock { $0.swap } }
    func hardware() throws -> HardwareInfo { state.withLock { $0.hardware } }

    func kernel() throws -> KernelInfo {
        try state.withLock {
            if let error = $0.kernelError { throw error }
            return $0.kernel
        }
    }

    func loadAverage() throws -> LoadAverage {
        try state.withLock {
            guard let load = $0.load else {
                throw SystemSourceError.callFailed(function: "getloadavg", code: 1)
            }
            return load
        }
    }

    func networkSnapshot() throws -> NetworkSnapshot {
        state.withLock { Self.next(&$0.networkSnapshots) }
            ?? NetworkSnapshot(takenAtNanoseconds: 0, interfaces: [])
    }

    func volumes() throws -> [Volume] { state.withLock { $0.volumes } }
    func sockets(pid: Int32?) throws -> [SocketRecord] {
        state.withLock { state in state.sockets.filter { pid == nil || $0.pid == pid } }
    }

    func powerStatus() throws -> PowerStatus {
        try state.withLock {
            if let error = $0.powerError { throw error }
            return $0.power
        }
    }

    func diskSnapshot() throws -> DiskSnapshot {
        state.withLock { Self.next(&$0.diskSnapshots) }
            ?? DiskSnapshot(takenAtNanoseconds: 0, devices: [])
    }
}

// MARK: Builders for invented data

enum Sample {
    static func usage(
        cpuSeconds: Double, footprint: UInt64 = 100 << 20, threads: Int = 4
    ) -> ProcessUsage {
        ProcessUsage(
            cpuTimeNanoseconds: UInt64(cpuSeconds * 1e9), footprintBytes: footprint,
            residentBytes: footprint / 2, threadCount: threads, diskReadBytes: 2048,
            diskWrittenBytes: 4096)
    }

    static func record(
        pid: Int32, name: String, parent: Int32 = 1, user: UInt32 = 501, usage: ProcessUsage?
    ) -> ProcessRecord {
        ProcessRecord(
            identity: ProcessIdentity(
                pid: pid, parentPID: parent, userID: user, name: name,
                path: "/Applications/\(name).app/Contents/MacOS/\(name)", state: .sleeping),
            usage: usage)
    }

    static func snapshot(at nanoseconds: UInt64, _ records: [ProcessRecord]) -> ProcessSnapshot {
        ProcessSnapshot(
            takenAtNanoseconds: nanoseconds,
            records: Dictionary(uniqueKeysWithValues: records.map { ($0.identity.pid, $0) }))
    }

    static func volume(
        _ mountPoint: String, fileSystem: String = "apfs", total: UInt64 = 500 << 30,
        available: UInt64 = 100 << 30
    ) -> Volume {
        Volume(
            mountPoint: mountPoint, device: "/dev/disk-test", fileSystem: fileSystem,
            totalBytes: total, availableBytes: available,
            isReadOnly: false, isLocal: true)
    }

    static func socket(
        pid: Int32, _ transport: SocketProtocol = .tcp, port: Int, state: String? = "LISTEN",
        remote: Int = 0
    ) -> SocketRecord {
        SocketRecord(
            pid: pid, transport: transport, localAddress: "127.0.0.1", localPort: port,
            remoteAddress: remote == 0 ? "0.0.0.0" : "10.0.0.2", remotePort: remote, state: state)
    }
}

// MARK: Driving the tools

/// Records the waits the tools ask for instead of performing them.
final class SleepRecorder: Sendable {
    private let recorded = Mutex<[Int]>([])
    var milliseconds: [Int] { recorded.withLock { $0 } }
    func record(_ value: Int) { recorded.withLock { $0.append(value) } }
}

/// The pid and path the server is told it runs as.
let invented = (processID: Int32(4242), binaryPath: "/Users/user/invented/apple-system-mcp")

struct ToolResult {
    var text: String
    var isError: Bool
}

func call(
    _ tool: String, _ arguments: [String: Value] = [:], source: FakeSystemSource,
    sleeps: SleepRecorder = SleepRecorder(),
    sleep: Sleep? = nil, timeout: Duration = SystemTools.defaultTimeout
) async -> ToolResult {
    let tools = SystemTools(
        source: source, sleep: sleep ?? { sleeps.record($0) },
        now: { Date(timeIntervalSince1970: 1_000_000 + 90_000) }, timeout: timeout,
        processID: invented.processID, binaryPath: invented.binaryPath)
    let result = await tools.handle(ToolCall(name: tool, arguments: arguments))
    return ToolResult(text: result.text, isError: result.isError)
}

// MARK: Reading a result

/// The value of a labelled row of a result (`  pressure    normal`), or `nil` when no row
/// starts with `label`. A test reads one field this way instead of looking for its value
/// anywhere in the text, where it could match another row by chance.
func field(_ label: String, in text: String) -> String? {
    for line in text.split(separator: "\n") {
        let trimmed = line.drop { $0 == " " }
        guard trimmed.hasPrefix(label + " ") else { continue }
        return trimmed.dropFirst(label.count).trimmingCharacters(in: .whitespaces)
    }
    return nil
}

/// The pieces of `pieces` found in `text`, in the order they first appear there, so a test
/// can assert the order of rows. A piece should be specific enough to match one row only.
func order(_ pieces: [String], in text: String) -> [String] {
    pieces.compactMap { piece in text.range(of: piece).map { (piece, $0.lowerBound) } }
        .sorted { $0.1 < $1.1 }.map(\.0)
}
