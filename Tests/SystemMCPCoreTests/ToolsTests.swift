import Foundation
import Testing

@testable import SystemMCPCore

/// Every tool driven end to end against an invented machine. No kernel, no real process.
@Suite("Tools")
struct ToolsTests {

    /// The rows of a process listing, each split into its columns: pid, CPU %, memory
    /// (number and unit, or n/a), threads, user, name.
    private func processRows(_ text: String) -> [[String]] {
        guard let header = text.range(of: "PID") else { return [] }
        return text[header.upperBound...].split(separator: "\n").dropFirst().map {
            $0.split(separator: " ").map(String.init)
        }
    }

    private func processNames(_ text: String) -> [String] {
        processRows(text).compactMap(\.last)
    }

    private func processRow(_ name: String, in text: String) -> [String]? {
        processRows(text).first { $0.last == name }
    }

    private func twoReadings(
        first: [ProcessRecord], second: [ProcessRecord], gap: UInt64 = 500_000_000
    ) -> FakeSystemSource {
        FakeSystemSource {
            $0.processSnapshots = [
                Sample.snapshot(at: 0, first), Sample.snapshot(at: gap, second),
            ]
        }
    }

    // MARK: Overview

    private func overviewSource() -> FakeSystemSource {
        FakeSystemSource {
            $0.coreTicks = [
                [CoreTicks(user: 100, system: 50, idle: 850, nice: 0), CoreTicks(user: 0, system: 0, idle: 1000, nice: 0)],
                [CoreTicks(user: 200, system: 100, idle: 1700, nice: 0), CoreTicks(user: 0, system: 0, idle: 2000, nice: 0)],
            ]
        }
    }

    @Test("The overview reports CPU as the tick delta across the sample, weighted over all cores")
    func overviewCPU() async {
        let sleeps = SleepRecorder()
        let result = await call("system_get_overview", source: overviewSource(), sleeps: sleeps)
        #expect(!result.isError)
        #expect(field("busy", in: result.text) == "7.5% (user 5.0% · system 2.5%)")
        #expect(field("idle", in: result.text) == "92.5%")
        #expect(result.text.contains("CPU, sampled over \(ToolCatalog.defaultSampleMilliseconds) ms\n"))
        #expect(sleeps.milliseconds == [ToolCatalog.defaultSampleMilliseconds])
    }

    @Test("per_core adds one line per core")
    func overviewPerCore() async {
        let result = await call("system_get_overview", ["per_core": .bool(true)], source: overviewSource())
        #expect(result.text.contains("\n  per core:\n    core  0  15.0%\n    core  1  0.0%\n"))

        let without = await call("system_get_overview", source: overviewSource())
        #expect(!without.text.contains("per core"))
    }

    @Test("sample_ms is clamped to the advertised range")
    func sampleIsClamped() async {
        let high = SleepRecorder()
        _ = await call("system_get_overview", ["sample_ms": .int(99_999)], source: overviewSource(), sleeps: high)
        #expect(high.milliseconds == [ToolCatalog.sampleRange.upperBound])
        let low = SleepRecorder()
        _ = await call("system_get_overview", ["sample_ms": .int(1)], source: overviewSource(), sleeps: low)
        #expect(low.milliseconds == [ToolCatalog.sampleRange.lowerBound])
    }

    @Test("The overview names the machine, the memory approximation and the pressure")
    func overviewContent() async {
        let source = overviewSource()
        source.state.withLock { $0.pressure = .warning }
        let result = await call("system_get_overview", source: source)
        let lines = result.text.split(separator: "\n").map(String.init)
        // Booted 90 000 s, 25 hours, before the fixed clock the tests run on.
        #expect(lines.first?.hasPrefix("macOS 99.0 (TEST1) · up 1d 1h · booted ") == true)
        #expect(lines.dropFirst().first == "Test Chip · 8 cores (4 Performance + 4 Efficiency) · 16 GB")
        let memory = FakeSystemSource.sampleMemory
        #expect(
            field("in use", in: result.text)
                == "\(Format.bytes(memory.usedBytes)) of \(Format.bytes(memory.totalBytes)) (an approximation: the system documents no exact formula)")
        #expect(field("pressure", in: result.text) == "warning")
        #expect(field("swap", in: result.text) == "1.0 GB used of 4.0 GB, encrypted")
        #expect(field("free", in: result.text) == Format.bytes(memory.freeBytes))
        #expect(field("load average", in: result.text) == "1.50 2.50 3.50  (1, 5 and 15 minutes)")
    }

    @Test("A failing extra leaves the rest of the overview intact")
    func overviewSurvivesMissingLoad() async {
        let source = overviewSource()
        source.state.withLock { $0.load = nil }
        let result = await call("system_get_overview", source: source)
        #expect(!result.isError)
        #expect(field("load average", in: result.text) == "unavailable")
        #expect(field("busy", in: result.text) == "7.5% (user 5.0% · system 2.5%)")
        #expect(field("pressure", in: result.text) == "normal")
    }

    @Test("A failing essential call is reported with its function and code")
    func overviewReportsFailure() async {
        let source = overviewSource()
        source.state.withLock {
            $0.coreTicksError = SystemSourceError.callFailed(function: "host_processor_info", code: 5)
        }
        let result = await call("system_get_overview", source: source)
        #expect(result.isError)
        #expect(result.text.hasPrefix("The system call host_processor_info failed (error code 5)."))
    }

    private struct LeakyError: LocalizedError {
        var errorDescription: String? { "could not open /Users/user/secret-project/notes.txt" }
    }

    @Test("An error the server does not own never has its description shown")
    func foreignErrorDescriptionDoesNotLeak() async {
        let source = overviewSource()
        source.state.withLock { $0.kernelError = LeakyError() }
        let result = await call("system_get_overview", source: source)
        #expect(result.isError)
        #expect(result.text.hasPrefix("The system call (unknown) failed (error code -1)."))
        #expect(!result.text.contains("secret-project"))
        #expect(!result.text.contains("/Users"))
    }

    // MARK: Process list

    private let alphaBefore = Sample.record(pid: 10, name: "alpha", usage: Sample.usage(cpuSeconds: 1.0, footprint: 300 << 20, threads: 10))
    private let betaBefore = Sample.record(pid: 20, name: "beta", usage: Sample.usage(cpuSeconds: 0.0, footprint: 900 << 20))
    private let gamma = Sample.record(pid: 30, name: "gamma", user: 0, usage: nil)

    private func listing() -> FakeSystemSource {
        twoReadings(
            first: [alphaBefore, betaBefore, gamma],
            second: [
                Sample.record(pid: 10, name: "alpha", usage: Sample.usage(cpuSeconds: 1.5, footprint: 300 << 20, threads: 10)),
                Sample.record(pid: 20, name: "beta", parent: 10, usage: Sample.usage(cpuSeconds: 0.25, footprint: 900 << 20)),
                gamma,
            ])
    }

    /// Four processes whose order by CPU, by memory, by name and by pid all differ, so a
    /// sort that ignored its key, or used another, would show the wrong order.
    private func ordering() -> FakeSystemSource {
        let kilo = Sample.record(pid: 1, name: "kilo", user: 0, usage: nil)
        return twoReadings(
            first: [
                Sample.record(pid: 5, name: "zulu", usage: Sample.usage(cpuSeconds: 1, footprint: 200 << 20)),
                Sample.record(pid: 20, name: "mike", usage: Sample.usage(cpuSeconds: 1, footprint: 50 << 20)),
                Sample.record(pid: 30, name: "alpha", usage: Sample.usage(cpuSeconds: 1, footprint: 100 << 20)),
                kilo,
            ],
            second: [
                Sample.record(pid: 5, name: "zulu", usage: Sample.usage(cpuSeconds: 1.05, footprint: 200 << 20)),
                Sample.record(pid: 20, name: "mike", usage: Sample.usage(cpuSeconds: 1.45, footprint: 50 << 20)),
                Sample.record(pid: 30, name: "alpha", usage: Sample.usage(cpuSeconds: 1.25, footprint: 100 << 20)),
                kilo,
            ])
    }

    @Test("Processes default to CPU descending, with unreadable rows last and shown as n/a")
    func processesByCPU() async throws {
        let result = await call("system_list_processes", source: ordering())
        #expect(!result.isError)
        #expect(processNames(result.text) == ["mike", "alpha", "zulu", "kilo"])
        // CPU seconds used over the 0.5 s between the readings, as a share of one core.
        #expect(processRow("mike", in: result.text)?[1] == "90.0")
        #expect(processRow("alpha", in: result.text)?[1] == "50.0")
        #expect(processRow("zulu", in: result.text)?[1] == "10.0")
        let kilo = try #require(processRow("kilo", in: result.text))
        #expect(kilo == ["1", "n/a", "n/a", "n/a", "root", "kilo"])
        #expect(result.text.hasPrefix("Processes: 4 visible; CPU and memory are readable for 3. The other 1 belong to other users"))
        #expect(result.text.contains("\n4 matching, ordered by CPU % (highest first, unreadable last), then pid"))
    }

    @Test("Sorting by memory puts the biggest first and unreadable last")
    func processesByMemory() async {
        let result = await call("system_list_processes", ["sort_by": .string("memory")], source: ordering())
        #expect(processNames(result.text) == ["zulu", "alpha", "mike", "kilo"])
        #expect(processRow("zulu", in: result.text)?[2...3] == ["200", "MB"])
    }

    @Test("Sorting by name and by pid is ascending")
    func processesByNameAndPID() async {
        let byName = await call("system_list_processes", ["sort_by": .string("name")], source: ordering())
        #expect(processNames(byName.text) == ["alpha", "kilo", "mike", "zulu"])
        let byPID = await call("system_list_processes", ["sort_by": .string("pid")], source: ordering())
        #expect(processNames(byPID.text) == ["kilo", "zulu", "mike", "alpha"])
    }

    @Test("Filters by name, user and parent each narrow the list")
    func processFilters() async {
        let byName = await call("system_list_processes", ["name_contains": .string("ALP")], source: listing())
        #expect(processNames(byName.text) == ["alpha"])
        #expect(byName.text.contains("\n1 matching, "))
        #expect(!byName.text.contains("Showing"))

        let byUser = await call("system_list_processes", ["user": .string("root")], source: listing())
        #expect(processNames(byUser.text) == ["gamma"])

        let byUID = await call("system_list_processes", ["user": .string("501")], source: listing())
        #expect(processNames(byUID.text) == ["alpha", "beta"])

        let byParent = await call("system_list_processes", ["parent_pid": .int(10)], source: listing())
        #expect(processNames(byParent.text) == ["beta"])

        let none = await call("system_list_processes", ["name_contains": .string("nothing")], source: listing())
        #expect(none.text.hasSuffix("\n\n  (no process matches those filters)"))
    }

    @Test("limit caps the rows, and a notice before them says how many match and where the next page starts")
    func processLimit() async {
        let result = await call("system_list_processes", ["limit": .int(2)], source: listing())
        #expect(result.text.hasPrefix("Showing 1–2 of 3 processes. Pass offset=2 for the next page.\n\n"))
        #expect(result.text.contains("\n3 matching, "))
        #expect(processNames(result.text) == ["alpha", "beta"])
    }

    @Test("A process absent from the first reading, or whose counter went backwards, has no CPU rate")
    func newAndRecycledProcessesHaveNoRate() async {
        let source = twoReadings(
            first: [Sample.record(pid: 50, name: "recycled", usage: Sample.usage(cpuSeconds: 5))],
            second: [
                Sample.record(pid: 50, name: "recycled", usage: Sample.usage(cpuSeconds: 1)),
                Sample.record(pid: 40, name: "newcomer", usage: Sample.usage(cpuSeconds: 2)),
            ])
        let result = await call("system_list_processes", source: source)
        for name in ["recycled", "newcomer"] {
            let row = processRow(name, in: result.text)
            // CPU % is missing; the memory read in the same reading is not.
            #expect(row?[1] == "n/a", "\(name)")
            #expect(row?[2...3] == ["100", "MB"], "\(name)")
        }
    }

    @Test("An unknown sort key is refused and the answer lists the valid ones")
    func badSortKey() async {
        let result = await call("system_list_processes", ["sort_by": .string("banana")], source: listing())
        #expect(result.isError)
        #expect(result.text.contains("expected one of: cpu, memory, name, pid"))
    }

    @Test("The CPU % header says it is of one core")
    func processHeaderExplainsUnits() async {
        let result = await call("system_list_processes", source: listing())
        #expect(result.text.contains(" CPU % is of one core: 100 is one core fully busy, and a process on four cores can reach 400.\n"))
    }

    // MARK: One process

    private func detail(
        cpu: Double, usage: Bool = true, children: [Int32] = [11, 12]
    ) -> ProcessDetail {
        ProcessDetail(
            record: Sample.record(pid: 10, name: "alpha", usage: usage ? Sample.usage(cpuSeconds: cpu) : nil),
            startTime: Date(timeIntervalSince1970: 1_000_000 + 90_000 - 3600),
            workingDirectory: "/tmp/work", childPIDs: children, openDescriptorCount: 7)
    }

    private func processSource(second: ProcessDetail?? = nil, usage: Bool = true) -> FakeSystemSource {
        FakeSystemSource {
            let secondReading: ProcessDetail? = second ?? Optional(detail(cpu: 1.5, usage: usage))
            $0.details[10] = [detail(cpu: 1.0, usage: usage), secondReading]
            $0.details[1] = [ProcessDetail(record: Sample.record(pid: 1, name: "launchd", parent: 0, user: 0, usage: nil))]
            $0.details[11] = [ProcessDetail(record: Sample.record(pid: 11, name: "child-a", parent: 10, usage: nil))]
            $0.details[12] = [ProcessDetail(record: Sample.record(pid: 12, name: "child-b", parent: 10, usage: nil))]
            $0.argumentsByPID[10] = ["/Applications/alpha", "--token", "hunter2", "--verbose"]
        }
    }

    @Test("One process: identity, CPU rate over the sample, memory, parent, children and directory")
    func processDetailContent() async {
        let result = await call("system_get_process", ["pid": .int(10)], source: processSource())
        #expect(!result.isError)
        #expect(result.text.hasPrefix("Process 10 — alpha\n"))
        #expect(field("state", in: result.text) == "sleeping")
        #expect(field("path", in: result.text) == "/Applications/alpha.app/Contents/MacOS/alpha")
        #expect(field("user", in: result.text) == "user (uid 501)")
        #expect(field("parent", in: result.text) == "1 (launchd)")
        #expect(field("started", in: result.text)?.hasSuffix(" (1h 0m ago)") == true)
        // 0.5 s of CPU over the 0.5 s between the readings: one core, fully busy.
        #expect(
            field("cpu", in: result.text)
                == "100.0% of one core over \(ToolCatalog.defaultSampleMilliseconds) ms · 1s of CPU time in total")
        #expect(field("memory", in: result.text) == "100 MB footprint · 50 MB resident")
        #expect(field("threads", in: result.text) == "4")
        #expect(field("disk", in: result.text) == "2.0 KB read · 4.0 KB written since it started")
        #expect(field("descriptors", in: result.text) == "7 open")
        #expect(field("directory", in: result.text) == "/tmp/work")
        #expect(field("children", in: result.text) == "11 (child-a), 12 (child-b)")
    }

    @Test("Arguments are withheld unless asked for, and masked when they are")
    func argumentsAreOptInAndMasked() async {
        let withheld = await call("system_get_process", ["pid": .int(10)], source: processSource())
        #expect(!withheld.text.contains("hunter2"))
        #expect(!withheld.text.contains("--verbose"))
        #expect(!withheld.text.contains("Arguments"))

        let requested = await call(
            "system_get_process", ["pid": .int(10), "include_arguments": .bool(true)], source: processSource())
        #expect(!requested.text.contains("hunter2"))
        #expect(
            requested.text.hasSuffix(
                """
                Arguments (best-effort masking of values that look like secrets; the environment is never read):
                  [0] /Applications/alpha
                  [1] --token
                  [2] <redacted>
                  [3] --verbose
                """))
    }

    @Test("Arguments that cannot be read say so instead of showing an empty list")
    func unreadableArguments() async {
        let source = processSource()
        source.state.withLock { $0.argumentsByPID[10] = nil }
        let result = await call(
            "system_get_process", ["pid": .int(10), "include_arguments": .bool(true)], source: source)
        #expect(result.text.hasSuffix("\n\nArguments: not readable for this process."))
    }

    @Test("A process that is not readable still shows its identity and says why usage is missing")
    func unreadableProcess() async {
        let result = await call("system_get_process", ["pid": .int(10)], source: processSource(usage: false))
        #expect(!result.isError)
        #expect(result.text.hasPrefix("Process 10 — alpha\n"))
        #expect(field("path", in: result.text) == "/Applications/alpha.app/Contents/MacOS/alpha")
        #expect(field("usage", in: result.text)?.hasPrefix("CPU, memory, threads and disk are not readable") == true)
        #expect(field("cpu", in: result.text) == nil)
        #expect(field("memory", in: result.text) == nil)
    }

    @Test("A process that exits during the sample is reported, not treated as an error")
    func processExitsDuringSample() async {
        let result = await call("system_get_process", ["pid": .int(10)], source: processSource(second: .some(nil)))
        #expect(!result.isError)
        #expect(
            result.text.contains(
                "The process exited during the \(ToolCatalog.defaultSampleMilliseconds) ms sample, so the CPU rate is not available."))
        #expect(field("cpu", in: result.text)?.hasPrefix("n/a · ") == true)
    }

    @Test("A pid that does not exist is an error that says pids go stale")
    func missingProcess() async {
        let result = await call("system_get_process", ["pid": .int(999)], source: processSource())
        #expect(result.isError)
        #expect(result.text.hasPrefix("No process with pid 999 exists right now."))
        #expect(result.text.contains("Process ids are reused and go stale quickly"))
    }

    @Test("pid is required")
    func pidRequired() async {
        let result = await call("system_get_process", source: processSource())
        #expect(result.isError)
        #expect(result.text.contains("Missing required argument 'pid'"))
    }

    // MARK: Network

    private func networkSource(second: UInt64 = 3000, sentSecond: UInt64 = 500) -> FakeSystemSource {
        func interfaces(received: UInt64, sent: UInt64) -> [NetworkInterface] {
            [
                NetworkInterface(name: "en0", isUp: true, isLoopback: false, addresses: ["192.168.0.2"], receivedBytes: received, sentBytes: sent),
                NetworkInterface(name: "lo0", isUp: true, isLoopback: true, addresses: ["127.0.0.1"], receivedBytes: 0, sentBytes: 0),
                NetworkInterface(name: "utun3", isUp: false, isLoopback: false, addresses: [], receivedBytes: 0, sentBytes: 0),
                NetworkInterface(name: "awdl0", isUp: true, isLoopback: false, addresses: [], receivedBytes: 0, sentBytes: 0),
            ]
        }
        return FakeSystemSource {
            $0.networkSnapshots = [
                NetworkSnapshot(takenAtNanoseconds: 0, interfaces: interfaces(received: 1000, sent: 500)),
                NetworkSnapshot(takenAtNanoseconds: 1_000_000_000, interfaces: interfaces(received: second, sent: sentSecond)),
            ]
        }
    }

    @Test("Network rates are the byte delta over the elapsed time")
    func networkRates() async {
        let result = await call("system_list_network", source: networkSource())
        #expect(!result.isError)
        // en0 received 2000 bytes and sent none in the one second between the readings.
        #expect(
            result.text.contains(
                """
                  en0 — up
                      192.168.0.2
                      received \(Format.bytes(3000)) (\(Format.bytesPerSecond(2000))) · sent 500 B (0 B/s)
                """))
        #expect(result.text.contains("rates are over \(ToolCatalog.defaultNetworkSampleMilliseconds) ms."))
    }

    @Test("Down or idle interfaces are hidden and counted, and shown on request")
    func networkHidesInactive() async {
        let hidden = await call("system_list_network", source: networkSource())
        #expect(!hidden.text.contains("utun3") && !hidden.text.contains("awdl0"))
        #expect(hidden.text.hasPrefix("Network interfaces: 2, ordered by name; 2 down or idle hidden (pass include_inactive to list them)."))
        #expect(order(["  en0 — up", "  lo0 — up, loopback"], in: hidden.text) == ["  en0 — up", "  lo0 — up, loopback"])

        let shown = await call("system_list_network", ["include_inactive": .bool(true)], source: networkSource())
        #expect(shown.text.hasPrefix("Network interfaces: 4, ordered by name."))
        #expect(shown.text.contains("  utun3 — down") && shown.text.contains("  awdl0 — up"))
    }

    @Test("sample_ms 0 returns totals only and does not wait")
    func networkWithoutSample() async {
        let sleeps = SleepRecorder()
        let result = await call("system_list_network", ["sample_ms": .int(0)], source: networkSource(), sleeps: sleeps)
        #expect(sleeps.milliseconds.isEmpty)
        #expect(!result.text.contains("rates are over"))
        #expect(!result.text.contains("B/s"))
        // The one reading taken is the first.
        #expect(result.text.contains("received \(Format.bytes(1000)) · sent 500 B\n"))
    }

    @Test("A counter that went backwards has no rate")
    func networkCounterReset() async {
        let result = await call("system_list_network", source: networkSource(second: 3000, sentSecond: 100))
        #expect(result.text.contains("(\(Format.bytesPerSecond(2000))) · sent 100 B (n/a)"))
    }

    // MARK: Volumes

    @Test("System-internal volumes are hidden by default and the data volume stays")
    func volumesHideSystemOnes() async {
        let source = FakeSystemSource {
            $0.volumes = [
                Sample.volume("/"), Sample.volume("/System/Volumes/Data"),
                Sample.volume("/System/Volumes/VM"), Sample.volume("/dev", fileSystem: "devfs"),
                Sample.volume("/Volumes/External", fileSystem: "exfat"),
                Sample.volume("/private/var/folders/xx/T/AppTranslocation/ABC", fileSystem: "nullfs"),
                Sample.volume("/Users/user/Library/DeviceFS", fileSystem: "devicefs"),
            ]
        }
        let defaults = await call("system_list_volumes", source: source)
        #expect(
            order(["\n  /\n", "\n  /System/Volumes/Data\n", "\n  /Volumes/External\n"], in: defaults.text)
                == ["\n  /\n", "\n  /System/Volumes/Data\n", "\n  /Volumes/External\n"])
        #expect(!defaults.text.contains("/System/Volumes/VM"))
        #expect(!defaults.text.contains("devfs"))
        #expect(!defaults.text.contains("nullfs") && !defaults.text.contains("devicefs"))
        #expect(defaults.text.hasPrefix("Volumes: 3, ordered by mount point; 4 system volumes hidden (pass include_hidden to list them)."))

        let all = await call("system_list_volumes", ["include_hidden": .bool(true)], source: source)
        #expect(all.text.hasPrefix("Volumes: 7, ordered by mount point."))
        #expect(all.text.contains("/System/Volumes/VM"))
        #expect(all.text.contains("devfs"))
        #expect(all.text.contains("nullfs") && all.text.contains("devicefs"))
    }

    @Test("Volume capacity shows total and the share an ordinary process may use")
    func volumeCapacity() async {
        let source = FakeSystemSource {
            $0.volumes = [Sample.volume("/", total: 400 << 30, available: 100 << 30)]
        }
        let result = await call("system_list_volumes", source: source)
        #expect(result.text.hasSuffix("\n\n  /\n      apfs on /dev/disk-test\n      400 GB total · 100 GB available (25%)"))
    }

    // MARK: Connections

    private func socketSource() -> FakeSystemSource {
        FakeSystemSource {
            $0.processSnapshots = [
                Sample.snapshot(at: 0, [
                    Sample.record(pid: 10, name: "alpha", usage: Sample.usage(cpuSeconds: 1)),
                    Sample.record(pid: 20, name: "beta", user: 0, usage: nil),
                ])
            ]
            $0.sockets = [
                Sample.socket(pid: 10, port: 3000),
                Sample.socket(pid: 10, port: 52000, state: "ESTABLISHED", remote: 443),
                Sample.socket(pid: 20, .udp, port: 5353, state: nil),
                Sample.socket(pid: 20, .udp, port: 0, state: nil),
                Sample.socket(pid: 99, port: 8080),
            ]
        }
    }

    @Test("By default only sockets waiting for traffic are listed, in port order, with the owner's name")
    func connectionsDefault() async {
        let result = await call("system_list_connections", source: socketSource())
        #expect(!result.isError)
        let rows = result.text.split(separator: "\n").filter { $0.hasPrefix("  TCP ") || $0.hasPrefix("  UDP ") }
            .map { $0.split(separator: " ").map(String.init) }
        // The unbound UDP socket is not waiting for anything and is not listed.
        #expect(
            rows == [
                ["TCP", "127.0.0.1:3000", "-", "LISTEN", "10", "alpha"],
                ["UDP", "127.0.0.1:5353", "-", "-", "20", "beta"],
                ["TCP", "127.0.0.1:8080", "-", "LISTEN", "99", "(exited)"],
            ])
        #expect(result.text.hasPrefix("Sockets: 3 matching, from 1 of 2 processes, ordered by local port, then pid."))
        #expect(result.text.contains("not visible without root"))
    }

    @Test("Connection filters: state, port, protocol and pid")
    func connectionFilters() async {
        func ports(_ result: ToolResult) -> [String] {
            result.text.split(separator: "\n").filter { $0.hasPrefix("  TCP ") || $0.hasPrefix("  UDP ") }
                .map { String($0.split(separator: " ")[1]) }
        }
        let established = await call("system_list_connections", ["state": .string("established")], source: socketSource())
        #expect(ports(established) == ["127.0.0.1:52000"])
        #expect(established.text.contains("10.0.0.2:443"))

        let byRemotePort = await call("system_list_connections", ["state": .string("all"), "port": .int(443)], source: socketSource())
        #expect(ports(byRemotePort) == ["127.0.0.1:52000"])

        let byLocalPort = await call("system_list_connections", ["state": .string("all"), "port": .int(5353)], source: socketSource())
        #expect(ports(byLocalPort) == ["127.0.0.1:5353"])

        let udp = await call("system_list_connections", ["state": .string("all"), "protocol": .string("udp")], source: socketSource())
        #expect(ports(udp) == ["127.0.0.1:0", "127.0.0.1:5353"])

        let byPID = await call("system_list_connections", ["state": .string("all"), "pid": .int(10)], source: socketSource())
        #expect(ports(byPID) == ["127.0.0.1:3000", "127.0.0.1:52000"])
        #expect(byPID.text.hasPrefix("Sockets: 2 matching, from process 10, ordered by local port.\n"))

        let unreadable = await call("system_list_connections", ["pid": .int(20)], source: socketSource())
        #expect(
            unreadable.text.hasPrefix(
                "Sockets: 1 matching, from process 20, ordered by local port. Its sockets are not visible: "))
    }

    @Test("An unknown state is refused")
    func badConnectionState() async {
        let result = await call("system_list_connections", ["state": .string("open")], source: socketSource())
        #expect(result.isError)
        #expect(result.text == "Argument 'state' is not valid: expected one of: listening, established, all")
    }

    // MARK: Status and routing

    @Test("Status reports how many processes are visible and how many are readable")
    func statusCounts() async {
        let source = FakeSystemSource {
            $0.processSnapshots = [
                Sample.snapshot(at: 0, [
                    Sample.record(pid: 10, name: "alpha", usage: Sample.usage(cpuSeconds: 1)),
                    Sample.record(pid: 20, name: "beta", usage: nil),
                ])
            ]
        }
        let result = await call("system_status", source: source)
        #expect(!result.isError)
        #expect(result.text.hasPrefix("System server \(SystemMCPServer.version): ready.\n"))
        #expect(field("binary", in: result.text) == invented.binaryPath)
        #expect(field("process", in: result.text) == "pid \(invented.processID)")
        #expect(field("macOS", in: result.text) == "99.0")
        #expect(field("processes", in: result.text) == "2 visible")
        #expect(field("readable", in: result.text)?.hasPrefix("1 with CPU and memory counters") == true)
    }

    @Test("Status shows a read that failed in place of its figure, and still answers")
    func statusReportsFailedReads() async {
        let source = FakeSystemSource {
            $0.kernelError = SystemSourceError.callFailed(function: "sysctlbyname(kern.osversion)", code: 2)
        }
        let result = await call("system_status", source: source)
        #expect(!result.isError)
        #expect(field("macOS", in: result.text) == "not readable: sysctlbyname(kern.osversion) failed (error code 2)")
        #expect(field("processes", in: result.text) == "0 visible")

        source.state.withLock {
            $0.kernelError = nil
            $0.processSnapshotError = SystemSourceError.callFailed(function: "proc_listallpids", code: 1)
        }
        let noTable = await call("system_status", source: source)
        #expect(!noTable.isError)
        #expect(field("macOS", in: noTable.text) == "99.0")
        #expect(field("processes", in: noTable.text) == "not readable: proc_listallpids failed (error code 1)")
        #expect(field("readable", in: noTable.text) == nil)
    }

    @Test("A name that is not a tool of this server is refused")
    func unknownTool() async {
        let result = await call("system_reboot", source: FakeSystemSource())
        #expect(result.isError)
        #expect(result.text == "'system_reboot' is not a tool of this server.")
    }

    @Test("An argument the tool does not take is refused, with the ones it takes")
    func unknownArgument() async {
        let misspelt = await call("system_list_processes", ["name": .string("alpha")], source: listing())
        #expect(misspelt.isError)
        #expect(
            misspelt.text
                == "'name' is not an argument of system_list_processes. It takes: limit, name_contains, offset, parent_pid, sample_ms, sort_by, user.")
        let status = await call("system_status", ["verbose": .bool(true)], source: FakeSystemSource())
        #expect(status.text == "'verbose' is not an argument of system_status. It takes no arguments.")
    }
}
