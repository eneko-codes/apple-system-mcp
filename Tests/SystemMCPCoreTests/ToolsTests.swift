import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Testing

@testable import SystemMCPCore

@Suite("Tools")
struct ToolsTests {
    private func pids(_ result: ToolResult) -> [Int] {
        (result.json["processes"]?.arrayValue ?? []).compactMap { $0.objectValue?[Field.pid]?.intValue }
    }

    private func childPIDs(_ result: ToolResult) -> [Int] {
        (result.json["proc_listchildpids"]?.arrayValue ?? []).compactMap { $0.objectValue?["pid"]?.intValue }
    }

    private let machine = FakeSystemSource {
        $0.processes = [
            Sample.process(pid: 10, name: "alpha", cpuTicks: 500, footprint: 300),
            Sample.process(pid: 11, name: "beta", parent: 10, cpuTicks: 900, footprint: 100),
            Sample.process(pid: 12, name: "gamma", parent: 10, user: 0, cpuTicks: nil, footprint: nil),
            Sample.process(pid: 13, name: "Delta", cpuTicks: 700, footprint: 200),
        ]
    }

    @Test("Every result starts from the reading: time, Mach clock and timebase")
    func readingHeader() async {
        let result = await call(ToolCatalog.processesName, source: machine)
        #expect(result.json["timestamp"]?.stringValue == "2026-01-02T03:04:05+00:00")
        #expect(result.json["mach_continuous_time"]?.intValue == 1000)
        #expect(result.json["mach_timebase_info"]?.objectValue?["denom"]?.intValue == 3)
    }

    @Test("Processes sort by cumulative CPU time, unreadable last, then pid")
    func sortByCPUTime() async {
        #expect(pids(await call(ToolCatalog.processesName, source: machine)) == [11, 13, 10, 12])
    }

    @Test("Processes sort by footprint, name or pid when asked")
    func otherSorts() async {
        #expect(pids(await call(ToolCatalog.processesName, ["sort_by": "memory"], source: machine)) == [10, 13, 11, 12])
        #expect(pids(await call(ToolCatalog.processesName, ["sort_by": "name"], source: machine)) == [10, 11, 13, 12])
        #expect(pids(await call(ToolCatalog.processesName, ["sort_by": "pid"], source: machine)) == [10, 11, 12, 13])
    }

    @Test("Processes filter by name, owner and parent, and say how many have counters")
    func filters() async {
        let byName = await call(ToolCatalog.processesName, ["name_contains": "DELTA"], source: machine)
        #expect(pids(byName) == [13])
        let byUser = await call(ToolCatalog.processesName, ["user": "root", "sort_by": "pid"], source: machine)
        #expect(pids(byUser) == [12])
        let byParent = await call(ToolCatalog.processesName, ["parent_pid": 10, "sort_by": "pid"], source: machine)
        #expect(pids(byParent) == [11, 12])
        #expect(byParent.json["visible_processes"]?.intValue == 4)
        #expect(byParent.json["processes_with_counters"]?.intValue == 3)
        #expect(byParent.json["matching_processes"]?.intValue == 2)
    }

    @Test("A process row carries the owner name beside the header fields")
    func ownerName() async throws {
        let row = try #require(
            await call(ToolCatalog.processesName, ["name_contains": "gamma"], source: machine)
                .json["processes"]?.arrayValue?.first?.objectValue)
        #expect(row[Field.userName]?.stringValue == "root")
        #expect(row[Field.footprint] == nil)
    }

    @Test("A sort key that is not offered is refused with the allowed ones")
    func unknownSortKey() async {
        let result = await call(ToolCatalog.processesName, ["sort_by": "cpu"], source: machine)
        #expect(result.isError)
        #expect(result.text.contains("cpu_time, memory, name, pid"))
    }

    @Test("Every tool refuses an argument its schema does not list, naming the ones it takes")
    func unlistedArguments() async {
        for tool in ToolCatalog.all() {
            let result = await call(tool.name, ["sample_ms": 500], source: machine)
            #expect(result.isError, "\(tool.name) accepted sample_ms")
            #expect(result.text.contains("'sample_ms' is not an argument of \(tool.name)"))
        }
    }

    @Test("Identifiers outside their range are refused, never moved to the nearest one")
    func identifiersAreRefused() async {
        let refusals: [(String, [String: Value])] = [
            (ToolCatalog.processesName, ["parent_pid": -1]),
            (ToolCatalog.processesName, ["parent_pid": .int(ToolCatalog.pidRange.upperBound + 1)]),
            (ToolCatalog.connectionsName, ["pid": -1]),
            (ToolCatalog.connectionsName, ["port": 0]),
            (ToolCatalog.connectionsName, ["port": .int(ToolCatalog.portRange.upperBound + 1)]),
            (ToolCatalog.assertionsName, ["pid": -1]),
            (ToolCatalog.processName, ["pid": .int(ToolCatalog.pidRange.upperBound + 1)]),
            (ToolCatalog.processName, ["pid": "10"]),
        ]
        for (tool, arguments) in refusals {
            let result = await call(tool, arguments, source: machine)
            #expect(result.isError, "\(tool) \(arguments)")
            #expect(!result.text.contains("was used"), "\(tool) \(arguments)")
        }
    }

    @Test("A process is filtered by numeric uid as well as by name")
    func userByNumber() async {
        #expect(pids(await call(ToolCatalog.processesName, ["user": "0", "sort_by": "pid"], source: machine)) == [12])
        #expect(pids(await call(ToolCatalog.processesName, ["user": "nobody-here"], source: machine)).isEmpty)
    }

    @Test("A choice is compared ignoring case and surrounding space, and a wrong one is refused")
    func choices() async {
        #expect(pids(await call(ToolCatalog.processesName, ["sort_by": " PID "], source: machine)) == [10, 11, 12, 13])
        let source = FakeSystemSource { $0.sockets = [Sample.socket(pid: 10, port: 22)] }
        #expect(await call(ToolCatalog.connectionsName, ["state": "sleeping"], source: source).isError)
        #expect(await call(ToolCatalog.connectionsName, ["protocol": "icmp"], source: source).isError)
        #expect(await call(ToolCatalog.volumesName, ["include_hidden": "yes"], source: source).isError)
    }

    @Test("The child pid page is moved at both ends like every other limit")
    func childLimitEdges() async {
        let source = FakeSystemSource {
            $0.details[10] = ["pbi_pid": 10, "pbi_uid": 501]
            $0.children[10] = Array(100..<110)
        }
        let high = ToolCatalog.childLimitRange.upperBound
        let over = await call(ToolCatalog.processName, ["pid": 10, "limit": .int(high + 1)], source: source)
        #expect(over.text.hasPrefix("limit=\(high + 1) is outside 1–\(high); \(high) was used."))
        let under = await call(ToolCatalog.processName, ["pid": 10, "limit": 0], source: source)
        #expect(under.text.hasPrefix("limit=0 is outside 1–\(high); 1 was used."))
        #expect(under.json["proc_listchildpids"]?.arrayValue?.count == 1)
    }

    @Test("A key that names a serial number is withheld from every pass-through, by its header name or by the word")
    func serialNumbersAreWithheld() {
        let published: [String: Any] = [
            "Hardware Serial Number": "INVENTED-0001", "SerialNumber": "INVENTED-0002",
            "SerialString": "INVENTED-0003", "Serial": "INVENTED-0004",
            "Vendor Specific Data": "INVENTED-0005", "Current Capacity": 80, "Watts": 70,
            "Nested": ["adapterSerial": "INVENTED-0006", "Name": "invented"],
        ]
        let record = NativeFields.record(coreFoundation: published, excluding: DarwinSystemSource.isWithheld)
        #expect(record.keys.sorted() == ["Current Capacity", "Nested", "Watts"])
        #expect(record["Nested"]?.objectValue?.keys.sorted() == ["Name"])
        #expect(DarwinSystemSource.isWithheld(kIOPSHardwareSerialNumberKey))
        #expect(DarwinSystemSource.isWithheld(kIOPSPowerAdapterSerialNumberKey))
        #expect(DarwinSystemSource.isWithheld(kIOPSVendorDataKey))
        #expect(DarwinSystemSource.isWithheld(kIOPMPSSerialKey))
        #expect(!DarwinSystemSource.isWithheld("Current Capacity"))
    }

    @Test("A process is read whole, with its owner, its child pids and no arguments unless asked")
    func oneProcess() async throws {
        let source = FakeSystemSource {
            $0.processes = [Sample.process(pid: 1, name: "launchd"), Sample.process(pid: 11, name: "kid")]
            $0.details[10] = ["pbi_pid": 10, "pbi_uid": 501, "pbi_ppid": 1, "pbi_comm": "alpha", "pti_threadnum": 4]
            $0.children[10] = [14, 12, 11]
            $0.argumentsByPID[10] = ["/bin/alpha", "--token", "abc123", "--verbose"]
        }
        let plain = await call(ToolCatalog.processName, ["pid": 10], source: source)
        #expect(plain.json["pti_threadnum"]?.intValue == 4)
        #expect(plain.json[Field.userName]?.stringValue == "user")
        #expect(plain.json[Field.processName]?.stringValue == "alpha")
        #expect(plain.json[Field.parentProcessName]?.stringValue == "launchd")
        #expect(plain.objects == [TouchedObject(name: "alpha", identifier: "10")])
        #expect(childPIDs(plain) == [11, 12, 14])
        let children = plain.json["proc_listchildpids"]?.arrayValue?.compactMap(\.objectValue)
        #expect(children?.first?[Field.processName]?.stringValue == "kid")
        #expect(children?.last?[Field.processName] == .null)
        #expect(!plain.text.contains("KERN_PROCARGS2"))

        let withArguments = await call(
            ToolCatalog.processName, ["pid": 10, "include_arguments": true], source: source)
        #expect(withArguments.text.contains("[1] --token\n[2] <redacted>\n[3] --verbose"))
        #expect(!withArguments.text.contains("abc123"))
    }

    @Test("Child pids are paged with the standard notice")
    func childPage() async {
        let source = FakeSystemSource {
            $0.details[10] = ["pbi_pid": 10, "pbi_uid": 501]
            $0.children[10] = Array(100..<110)
        }
        let result = await call(ToolCatalog.processName, ["pid": 10, "limit": 4, "offset": 4], source: source)
        #expect(result.text.hasPrefix("Showing 5–8 of 10 child pids. Pass offset=8 for the next page.\n\n"))
        #expect(childPIDs(result) == [104, 105, 106, 107])
    }

    @Test("A process that has exited is reported, and a pid out of range is refused")
    func missingProcess() async {
        let gone = await call(ToolCatalog.processName, ["pid": 77], source: machine)
        #expect(gone.isError)
        #expect(gone.text == ToolError.processNotFound(pid: 77).message)
        let outOfRange = await call(ToolCatalog.processName, ["pid": -1], source: machine)
        #expect(outOfRange.isError)
        let missing = await call(ToolCatalog.processName, source: machine)
        #expect(missing.text == ToolError.missingArgument("pid").message)
    }

    @Test("Arguments of a process the caller cannot read are reported as not readable")
    func unreadableArguments() async {
        let source = FakeSystemSource { $0.details[1] = ["pbsi_pid": 1, "pbsi_uid": 0] }
        let result = await call(ToolCatalog.processName, ["pid": 1, "include_arguments": true], source: source)
        #expect(result.text.contains("KERN_PROCARGS2 arguments: not readable for this process."))
    }

    @Test("Status reports the version, the binary and how many processes it can read")
    func status() async {
        let result = await call(ToolCatalog.statusName, source: machine)
        #expect(result.json["version"]?.stringValue == SystemMCPServer.version)
        #expect(result.json["binary"]?.stringValue == invented.binaryPath)
        #expect(result.json["pid"]?.intValue == Int(invented.processID))
        #expect(result.json["kern.osproductversion"]?.stringValue == "99.0")
        let counts = result.json["processes"]?.objectValue
        #expect(counts?["visible"]?.intValue == 4)
        #expect(counts?["readable"]?.intValue == 3)
    }

    @Test("Status shows a failed read in place of its figure")
    func statusFailure() async {
        let source = FakeSystemSource {
            $0.machineError = SystemSourceError.callFailed(function: "sysctlbyname(kern.osproductversion)", code: 2)
            $0.processTableError = SystemSourceError.unexpectedShape(function: "proc_listallpids")
        }
        let result = await call(ToolCatalog.statusName, source: source)
        #expect(!result.isError)
        #expect(result.json["kern.osproductversion"]?.stringValue == "not readable: sysctlbyname(kern.osproductversion) failed (error code 2)")
        #expect(result.json["processes"]?.stringValue == "not readable: proc_listallpids answered in an unexpected shape")
    }

    @Test("The overview and the power readings are passed through under the system's names")
    func passThrough() async {
        let source = FakeSystemSource {
            $0.machine = ["hw.memsize": 17_179_869_184, "host_statistics64": ["free_count": 5000]]
            $0.powerSources = ["IOPSGetProvidingPowerSourceType": "AC Power"]
            $0.thermal = ["ProcessInfo.thermalState": "fair", "IOPMGetThermalWarningLevel": .null]
            $0.adapter = ["Watts": 70]
        }
        let overview = await call(ToolCatalog.overviewName, source: source)
        #expect(overview.json["hw.memsize"]?.intValue == 17_179_869_184)
        #expect(overview.json["host_statistics64"]?.objectValue?["free_count"]?.intValue == 5000)
        #expect(await call(ToolCatalog.batteryName, source: source).json["IOPSGetProvidingPowerSourceType"]?.stringValue == "AC Power")
        #expect(await call(ToolCatalog.thermalName, source: source).json["ProcessInfo.thermalState"]?.stringValue == "fair")
        let adapter = await call(ToolCatalog.adapterName, source: source)
        #expect(adapter.json["IOPSCopyExternalPowerAdapterDetails"]?.objectValue?["Watts"]?.intValue == 70)
    }

    @Test("No adapter attached reads as null, not as an error")
    func noAdapter() async {
        let result = await call(ToolCatalog.adapterName, source: FakeSystemSource())
        #expect(!result.isError)
        #expect(result.json["IOPSCopyExternalPowerAdapterDetails"] == .null)
    }

    @Test("Interfaces in name order, inactive ones counted and listed on request")
    func interfaces() async {
        let source = FakeSystemSource {
            $0.interfaces = [
                Sample.interface("en10"), Sample.interface("en2"), Sample.interface("utun0", up: false),
                Sample.interface("gif0", addresses: [], received: 0),
            ]
        }
        func names(_ result: ToolResult) -> [String] {
            (result.json["interfaces"]?.arrayValue ?? []).compactMap { $0.objectValue?[Field.interfaceName]?.stringValue }
        }
        let shown = await call(ToolCatalog.networkName, source: source)
        #expect(names(shown) == ["en2", "en10"])
        #expect(shown.text.hasPrefix("2 interfaces are not shown. Pass include_inactive=true to include them.\n\n"))
        let all = await call(ToolCatalog.networkName, ["include_inactive": true], source: source)
        #expect(names(all) == ["en2", "en10", "gif0", "utun0"])
        #expect(!all.text.contains("are not shown"))
    }

    @Test("Volumes hide system mounts unless asked, in mount point order")
    func volumes() async {
        let source = FakeSystemSource {
            $0.volumes = [
                Sample.volume("/System/Volumes/Data"), Sample.volume("/dev", fileSystem: "devfs"),
                Sample.volume("/"), Sample.volume("/System/Volumes/VM"), Sample.volume("/Volumes/Backup"),
            ]
        }
        func mounts(_ result: ToolResult) -> [String] {
            (result.json["volumes"]?.arrayValue ?? []).compactMap { $0.objectValue?[Field.mountPoint]?.stringValue }
        }
        let shown = await call(ToolCatalog.volumesName, source: source)
        #expect(mounts(shown) == ["/", "/System/Volumes/Data", "/Volumes/Backup"])
        #expect(shown.text.hasPrefix("2 volumes are not shown. Pass include_hidden=true to include them.\n\n"))
        #expect(mounts(await call(ToolCatalog.volumesName, ["include_hidden": true], source: source)).count == 5)
    }

    @Test("Connections list sockets waiting for traffic by local port, and others on request")
    func connections() async {
        let source = FakeSystemSource {
            $0.processes = [Sample.process(pid: 10, name: "alpha"), Sample.process(pid: 11, name: "beta")]
            $0.sockets = [
                Sample.socket(pid: 11, port: 8080), Sample.socket(pid: 10, port: 22),
                Sample.socket(pid: 10, port: 5000, tcpState: 4, remote: 443),
                Sample.socket(pid: 10, port: 5353, tcpState: nil, protocolNumber: 17),
                Sample.socket(pid: 10, port: 0, tcpState: nil, protocolNumber: 17),
            ]
        }
        func ports(_ result: ToolResult) -> [Int] {
            (result.json["sockets"]?.arrayValue ?? []).compactMap { $0.objectValue?[Field.localPort]?.intValue }
        }
        #expect(ports(await call(ToolCatalog.connectionsName, source: source)) == [22, 5353, 8080])
        #expect(ports(await call(ToolCatalog.connectionsName, ["state": "established"], source: source)) == [5000])
        #expect(ports(await call(ToolCatalog.connectionsName, ["state": "all"], source: source)) == [0, 22, 5000, 5353, 8080])
        #expect(ports(await call(ToolCatalog.connectionsName, ["protocol": "udp"], source: source)) == [5353])
        #expect(ports(await call(ToolCatalog.connectionsName, ["state": "all", "port": 443], source: source)) == [5000])
        #expect(ports(await call(ToolCatalog.connectionsName, ["pid": 11], source: source)) == [8080])
        let owner = await call(ToolCatalog.connectionsName, ["pid": 11], source: source)
        #expect(owner.json["sockets"]?.arrayValue?.first?.objectValue?[Field.processName]?.stringValue == "beta")
        #expect(await call(ToolCatalog.connectionsName, ["port": 70_000], source: source).isError)
    }

    @Test("Power assertions list the system-wide levels and one page of processes in pid order")
    func assertions() async {
        let source = FakeSystemSource {
            $0.processes = [Sample.process(pid: 5, name: "sleeper"), Sample.process(pid: 30, name: "player")]
            $0.assertionStatus = ["PreventUserIdleSystemSleep": 1]
            $0.assertionsByProcess = [
                30: [["AssertType": "NoDisplaySleepAssertion"]], 5: [["AssertType": "PreventSystemSleep"]],
            ]
        }
        let all = await call(ToolCatalog.assertionsName, source: source)
        #expect(all.json["IOPMCopyAssertionsStatus"]?.objectValue?["PreventUserIdleSystemSleep"]?.intValue == 1)
        let rows = all.json["IOPMCopyAssertionsByProcess"]?.arrayValue?.compactMap { $0.objectValue?["pid"]?.intValue }
        #expect(rows == [5, 30])
        let names = all.json["IOPMCopyAssertionsByProcess"]?.arrayValue?.compactMap { $0.objectValue?[Field.processName]?.stringValue }
        #expect(names == ["sleeper", "player"])
        #expect(all.objects == [TouchedObject(name: "sleeper", identifier: "5"), TouchedObject(name: "player", identifier: "30")])
        let one = await call(ToolCatalog.assertionsName, ["pid": 30], source: source)
        #expect(one.json["IOPMCopyAssertionsByProcess"]?.arrayValue?.count == 1)
    }

    @Test("Scheduled power events come in the system's order")
    func events() async {
        let source = FakeSystemSource {
            $0.events = [["type": "wake", "scheduledby": "alpha"], ["type": "shutdown", "scheduledby": "beta"]]
        }
        let result = await call(ToolCatalog.eventsName, ["limit": 1], source: source)
        #expect(result.text.hasPrefix("Showing 1–1 of 2 events. Pass offset=1 for the next page.\n\n"))
        #expect(result.json["IOPMCopyScheduledPowerEvents"]?.arrayValue?.count == 1)
    }

    @Test("Storage drivers sort by BSD name, numerically")
    func disks() async {
        let source = FakeSystemSource {
            $0.disks = [
                [Field.busName: "disk10", "IORegistryEntryGetRegistryEntryID": 1],
                [Field.busName: "disk2", "IORegistryEntryGetRegistryEntryID": 2],
            ]
        }
        let names = await call(ToolCatalog.disksName, source: source).json["drivers"]?.arrayValue?
            .compactMap { $0.objectValue?[Field.busName]?.stringValue }
        #expect(names == ["disk2", "disk10"])
    }

    @Test("A failed system call becomes a generic failure that names no path")
    func systemFailure() async {
        let source = FakeSystemSource { $0.processTableError = SystemSourceError.callFailed(function: "proc_listallpids", code: 1) }
        let result = await call(ToolCatalog.processesName, source: source)
        #expect(result.isError)
        #expect(result.text == ToolError.systemFailure(function: "proc_listallpids", code: 1).message)
    }

    @Test("An unknown tool is refused")
    func unknownTool() async {
        #expect(await call("system_kill", source: machine).isError)
    }

    @Test("Processes without counters are announced before the data, and so are sockets held back by state")
    func announcements() async {
        let listing = await call(ToolCatalog.processesName, source: machine)
        #expect(listing.text.hasPrefix("1 of 4 processes belong to other users or to the system;"))
        let source = FakeSystemSource {
            $0.processes = [Sample.process(pid: 10, name: "alpha")]
            $0.sockets = [Sample.socket(pid: 10, port: 22), Sample.socket(pid: 10, port: 5000, tcpState: 4, remote: 443)]
        }
        let sockets = await call(ToolCatalog.connectionsName, source: source)
        #expect(sockets.text.hasPrefix("1 sockets are not shown. Pass state=all to include them.\n\n"))
    }

    @Test("A listing names each process it shows beside its pid, and its parent")
    func processesNamed() async {
        let source = FakeSystemSource {
            $0.processes = [
                Sample.process(pid: 1, name: "launchd", parent: 0), Sample.process(pid: 20, name: "child", parent: 1),
                Sample.process(pid: 21, name: "orphan", parent: 999),
            ]
        }
        let result = await call(ToolCatalog.processesName, ["sort_by": "pid"], source: source)
        let rows = result.json["processes"]?.arrayValue?.compactMap(\.objectValue) ?? []
        #expect(rows.map { $0[Field.processName]?.stringValue } == ["launchd", "child", "orphan"])
        #expect(rows.map { $0[Field.parentProcessName] } == [.null, "launchd", .null])
        #expect(result.objects == [
            TouchedObject(name: "launchd", identifier: "1"), TouchedObject(name: "child", identifier: "20"),
            TouchedObject(name: "orphan", identifier: "21"),
        ])
        #expect(result.count == 3)
    }

    @Test("Each listing reports the objects of the page it returned, and a count that includes the ones it names")
    func objectsOfListings() async {
        let source = FakeSystemSource {
            $0.processes = [Sample.process(pid: 10, name: "alpha"), Sample.process(pid: 11, name: "beta")]
            $0.interfaces = [Sample.interface("en0"), Sample.interface("en1")]
            $0.volumes = [Sample.volume("/"), Sample.volume("/Volumes/Backup")]
            $0.disks = [[Field.busName: "disk0", "IORegistryEntryGetRegistryEntryID": 1]]
            $0.sockets = [Sample.socket(pid: 10, port: 22), Sample.socket(pid: 10, port: 80), Sample.socket(pid: 11, port: 81)]
            $0.events = [["type": "wake"], ["type": "sleep"]]
            $0.powerSources = ["IOPSGetPowerSourceDescription": [["Name": "InternalBattery-0"]]]
        }
        #expect(await call(ToolCatalog.networkName, source: source).objects.map(\.name) == ["en0", "en1"])
        #expect(await call(ToolCatalog.volumesName, source: source).objects.map(\.name) == ["/", "/Volumes/Backup"])
        #expect(await call(ToolCatalog.disksName, source: source).objects.map(\.name) == ["disk0"])
        #expect(await call(ToolCatalog.batteryName, source: source).objects.map(\.name) == ["InternalBattery-0"])
        let sockets = await call(ToolCatalog.connectionsName, source: source)
        #expect(sockets.objects == [TouchedObject(name: "alpha", identifier: "10"), TouchedObject(name: "beta", identifier: "11")])
        #expect(sockets.count == 3)
        let events = await call(ToolCatalog.eventsName, source: source)
        #expect(events.objects.isEmpty && events.count == 2)
        for tool in [ToolCatalog.statusName, ToolCatalog.overviewName, ToolCatalog.adapterName, ToolCatalog.thermalName] {
            let result = await call(tool, source: source)
            #expect(!result.isError && result.objects.isEmpty, "\(tool)")
        }
    }

    @Test("A failure names the process it was about, with its kind and no text of the error")
    func failureNamesTheObject() async {
        let gone = await call(ToolCatalog.processName, ["pid": 77], source: machine)
        #expect(gone.failure == "ToolError.processNotFound")
        #expect(gone.objects == [TouchedObject(name: "pid 77", identifier: "77")])
        let broken = FakeSystemSource { $0.processTableError = SystemSourceError.callFailed(function: "proc_listallpids", code: 1) }
        let failed = await call(ToolCatalog.processesName, source: broken)
        #expect(failed.failure == "SystemSourceError.callFailed" && failed.objects.isEmpty)
    }
}
