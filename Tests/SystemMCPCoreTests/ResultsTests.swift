import Foundation
import IOKit
import Testing

@testable import SystemMCPCore

@Suite("Results explain themselves")
struct ResultsTests {
    private let machine = FakeSystemSource {
        $0.processes = [
            Sample.process(pid: 1, name: "launchd", parent: 0, user: 0, cpuTicks: nil, footprint: nil),
            Sample.process(pid: 10, name: "alpha"),
        ]
        $0.details[1] = ["pbsi_pid": 1, "pbsi_ppid": 0, "pbsi_uid": 0, "proc_pidpath": "/sbin/launchd"]
        $0.details[10] = [
            "pbi_pid": 10, "pbi_uid": 501, "pbi_comm": "alpha", "pbi_status": 2, "ri_user_time": 5,
            "ri_phys_footprint": 100, "ri_energy_nj": 7, "pti_total_user": 5,
        ]
        $0.argumentsByPID[10] = ["/bin/alpha", "--token", "invented-secret-text", "--verbose"]
        $0.sockets = [
            Sample.socket(pid: 10, port: 22), Sample.socket(pid: 10, port: 53, tcpState: nil, protocolNumber: 17),
        ]
    }

    private func fields(_ result: ToolResult, inUnit unit: String) -> [String] {
        (result.json["units"]?.objectValue ?? [:]).filter { $0.key.hasPrefix(unit) }.values
            .flatMap { $0.arrayValue ?? [] }.compactMap(\.stringValue)
    }

    private func meaning(_ result: ToolResult, _ field: String, _ code: String) -> String? {
        result.json["meanings"]?.objectValue?[field]?.objectValue?[code]?.stringValue
    }

    @Test("A result states the unit of each field it holds, and of no other")
    func units() async {
        let process = await call(ToolCatalog.processName, ["pid": 10], source: machine)
        #expect(fields(process, inUnit: "Mach ticks").contains("ri_user_time"))
        #expect(fields(process, inUnit: "Mach ticks").contains("pti_total_user"))
        #expect(fields(process, inUnit: "bytes") == ["ri_phys_footprint"])
        #expect(fields(process, inUnit: "nanojoules") == ["ri_energy_nj"])
        let volumes = await call(
            ToolCatalog.volumesName, source: FakeSystemSource { $0.volumes = [Sample.volume("/")] })
        #expect(fields(volumes, inUnit: "blocks of f_bsize bytes") == ["f_bavail", "f_blocks"])
    }

    @Test("Current is milliamps in a power source and has no stated unit in the raw battery data, where it is a charge")
    func sameNameTwoMeanings() async {
        let source = FakeSystemSource {
            $0.powerSources = [
                "IOPSGetPowerSourceDescription": [["Name": "InventedBattery", "Current": 900, "Time to Empty": -1]],
                "IOPMCopyBatteryInfo": [["Current": 4000]], "IOPSGetTimeRemainingEstimate": .double(-2),
            ]
        }
        let result = await call(ToolCatalog.batteryName, source: source)
        #expect(fields(result, inUnit: "milliamps") == ["IOPSGetPowerSourceDescription.Current"])
        #expect(meaning(result, "Time to Empty", "-1") == "still being calculated")
        #expect(meaning(result, "IOPSGetTimeRemainingEstimate", "-2") == "no limit: on external power")
    }

    @Test("A code is explained with the values present, and no others")
    func meanings() async {
        let sockets = await call(ToolCatalog.connectionsName, source: machine)
        #expect(meaning(sockets, "soi_protocol", "6") == "TCP")
        #expect(meaning(sockets, "soi_protocol", "17") == "UDP")
        let udp = await call(ToolCatalog.connectionsName, ["protocol": "udp"], source: machine)
        #expect(meaning(udp, "soi_protocol", "6") == nil)
        let process = await call(ToolCatalog.processName, ["pid": 10], source: machine)
        #expect(meaning(process, "pbi_status", "2") == "runnable")
        let network = await call(
            ToolCatalog.networkName, source: FakeSystemSource { $0.interfaces = [Sample.interface("en0")] })
        #expect(meaning(network, "ifm_flags", "1") == "up")
        let volumes = await call(
            ToolCatalog.volumesName,
            source: FakeSystemSource {
                var volume = Sample.volume("/")
                volume["f_flags"] = 0x1001
                $0.volumes = [volume]
            })
        #expect(meaning(volumes, "f_flags", "4097") == "read-only, local")
        let thermal = await call(
            ToolCatalog.thermalName, source: FakeSystemSource { $0.thermal = ["IOPMGetThermalWarningLevel": 100] })
        #expect(meaning(thermal, "IOPMGetThermalWarningLevel", "100") == "danger: thermal pressure may slow the system")
        let overview = await call(
            ToolCatalog.overviewName,
            source: FakeSystemSource { $0.machine = ["kern.memorystatus_vm_pressure_level": 4] })
        #expect(meaning(overview, "kern.memorystatus_vm_pressure_level", "4") == "critical")
    }

    @Test("A process macOS does not let the server read says which fields are absent and why")
    func unreadableProcess() async {
        let hidden = await call(ToolCatalog.processName, ["pid": 1], source: machine)
        #expect(!hidden.isError)
        #expect(hidden.text.hasPrefix("macOS did not let this server read"))
        #expect(hidden.text.contains("launchd (pid 1), owned by root"))
        let readable = await call(ToolCatalog.processName, ["pid": 10], source: machine)
        #expect(readable.text.hasPrefix("{"))
    }

    @Test("Sockets asked of one process speak of that process only")
    func socketsOfOneProcess() async {
        let readable = await call(ToolCatalog.connectionsName, ["pid": 10], source: machine)
        #expect(readable.text.hasPrefix("{"))
        let hidden = await call(ToolCatalog.connectionsName, ["pid": 1], source: machine)
        #expect(hidden.text.contains("macOS did not let this server read the sockets of launchd (pid 1), owned by root"))
        #expect(!hidden.text.contains("of 2 processes"))
    }

    @Test("A filter naming a process that does not exist is an error, not an empty list")
    func absentProcess() async {
        for (tool, argument) in [
            (ToolCatalog.connectionsName, "pid"), (ToolCatalog.assertionsName, "pid"),
            (ToolCatalog.processesName, "parent_pid"), (ToolCatalog.processArgumentsName, "pid"),
        ] {
            let result = await call(tool, [argument: 77], source: machine)
            #expect(result.isError, "\(tool)")
            #expect(result.text == ToolError.processNotFound(pid: 77).message, "\(tool)")
        }
    }

    @Test("An empty listing says what was searched")
    func emptyListings() async {
        let bare = FakeSystemSource()
        let expected: [(String, [String: Value], FakeSystemSource, String)] = [
            (ToolCatalog.processesName, ["user": "nobody-here"], machine, "None of the 2 processes matches user=nobody-here."),
            (ToolCatalog.connectionsName, ["port": 9], machine, "No socket matches state=listening, protocol=all, port=9."),
            (ToolCatalog.assertionsName, ["pid": 10], machine, "alpha (pid 10) holds no power assertion."),
            (ToolCatalog.assertionsName, [:], bare, "No process holds a power assertion."),
            (ToolCatalog.eventsName, [:], bare, "No power event is scheduled."),
            (ToolCatalog.disksName, [:], bare, "macOS published no storage driver with I/O counters."),
            (ToolCatalog.volumesName, [:], bare, "No volume is mounted besides the ones macOS hides from browsing."),
            (ToolCatalog.networkName, [:], bare, "No interface is up with an address or traffic."),
            (ToolCatalog.batteryName, [:], bare, "macOS published no battery or UPS."),
            (ToolCatalog.adapterName, [:], bare, "macOS reported no external power adapter"),
        ]
        for (tool, arguments, source, text) in expected {
            let result = await call(tool, arguments, source: source)
            #expect(!result.isError, "\(tool)")
            #expect(result.text.contains(text), "\(tool): \(result.text.prefix(300))")
        }
    }

    @Test("The arguments of a process have their own tool, with secrets masked")
    func processArguments() async {
        let result = await call(ToolCatalog.processArgumentsName, ["pid": 10], source: machine)
        #expect(result.text.contains("[1] --token\n[2] <redacted>\n[3] --verbose"))
        #expect(!result.text.contains("invented-secret-text"))
        #expect(result.json[Field.processName]?.stringValue == "alpha")
        #expect(result.objects == [TouchedObject(name: "alpha", identifier: "10")])
        #expect(await call(ToolCatalog.processName, ["pid": 10, "include_arguments": true], source: machine).isError)
    }

    @Test("Arguments macOS withholds are an error that names the owner")
    func withheldArguments() async {
        let result = await call(ToolCatalog.processArgumentsName, ["pid": 1], source: machine)
        #expect(result.isError)
        #expect(result.text.contains("launchd (pid 1), owned by root"))
        #expect(result.objects == [TouchedObject(name: "launchd", identifier: "1")])
    }

    @Test("Your own process that gives no arguments is not blamed on permissions")
    func ownExitingProcess() async {
        let source = FakeSystemSource { $0.details[10] = ["pbsi_pid": 10, "pbsi_uid": 501, "pbsi_comm": "alpha"] }
        for tool in [ToolCatalog.processArgumentsName, ToolCatalog.processName] {
            let result = await call(tool, ["pid": 10], source: source)
            #expect(result.text.contains("it may be exiting"), "\(tool)")
            #expect(!result.text.contains("same user"), "\(tool)")
        }
    }

    @Test("Withheld arguments say what to do instead")
    func withheldArgumentsNextStep() async {
        let result = await call(ToolCatalog.processArgumentsName, ["pid": 1], source: machine)
        #expect(result.text.contains("system_get_process still reads its path and owner"))
    }

    @Test("Flag words cover every bit, and an unknown bit is shown as one")
    func everyFlagBit() {
        #expect(FieldGuide.meaningsByField["pbi_flags"]?(0x40) == "has a control terminal device")
        #expect(FieldGuide.meaningsByField["pbi_flags"]?(0x600) == "to be terminated if resources run out")
        #expect(FieldGuide.meaningsByField["ifm_flags"]?(0x1 | 0x10000) == "up, other bits 0x10000")
        #expect(FieldGuide.meaningsByField["f_flags"]?(0) == nil)
    }

    @Test("A very long page of children shrinks and says so instead of losing the data")
    func wideChildren() async {
        let source = FakeSystemSource {
            $0.processes = (0..<400).map { Sample.process(pid: 1000 + $0, name: String(repeating: "c", count: 120)) }
            $0.details[10] = ["pbi_pid": 10, "pbi_uid": 501, "ri_phys_footprint": 1]
            $0.children[10] = (0..<400).map { Int32(1000 + $0) }
        }
        let result = await call(ToolCatalog.processName, ["pid": 10, "limit": 400], source: source)
        #expect(result.text.utf16.count <= ToolStandard.longestResult)
        #expect(result.text.contains("Showing 1–200 of 400 child pids. Pass offset=200"))
        #expect(result.json["proc_listchildpids"]?.arrayValue?.count == 200)
    }

    @Test("The time-out error advises a filter without assuming the tool has one")
    func timeoutAdvice() {
        #expect(ToolError.timedOut(seconds: 30).message.contains("if the tool takes one"))
    }

    @Test("A scheduled event names the process beside its pid, and keeps the pid of one that is gone")
    func eventProcessNames() async {
        let source = FakeSystemSource {
            $0.processes = [Sample.process(pid: 10, name: "alpha")]
            $0.events = [["appPID": 10, "eventtype": "wake"], ["appPID": 11, "eventtype": "wake"]]
        }
        let result = await call(ToolCatalog.eventsName, source: source)
        let events = (result.json["IOPMCopyScheduledPowerEvents"]?.arrayValue ?? []).compactMap(\.objectValue)
        #expect(events.map { $0["process_name"]?.stringValue } == ["alpha", nil])
        #expect(events.map { $0["appPID"]?.intValue } == [10, 11])
        #expect(result.objects == [TouchedObject(name: "alpha", identifier: "10")])
    }

    @Test("A reading this Mac does not support is not published, and any other refusal is a failure")
    func unsupportedReading() {
        for status in [kIOReturnUnsupported, kIOReturnNotFound] {
            #expect(throws: SystemSourceError.notPublished(function: "invented")) {
                try DarwinSystemSource.requirePublished(status, by: "invented")
            }
        }
        #expect(throws: SystemSourceError.callFailed(function: "invented", code: kIOReturnNotPermitted)) {
            try DarwinSystemSource.requirePublished(kIOReturnNotPermitted, by: "invented")
        }
        #expect(throws: Never.self) { try DarwinSystemSource.requirePublished(kIOReturnSuccess, by: "invented") }
    }

    @Test("An interface's change time has its unit, and a process without a terminal says so")
    func timesAndTerminals() async {
        let network = await call(
            ToolCatalog.networkName,
            source: FakeSystemSource {
                var interface = Sample.interface("en0")
                interface["ifi_lastchange"] = ["tv_sec": 1_767_323_045, "tv_usec": 0]
                $0.interfaces = [interface]
            })
        #expect(fields(network, inUnit: "seconds since 1970 UTC") == ["tv_sec"])
        #expect(fields(network, inUnit: "microseconds after tv_sec") == ["tv_usec"])
        #expect(FieldGuide.meaningsByField["e_tdev"]?(4_294_967_295) == "no controlling terminal")
        #expect(FieldGuide.meaningsByField["e_tdev"]?(268_435_456) == nil)
    }

    private func signatureResult(_ signature: Record?) async -> ToolResult {
        await call(
            ToolCatalog.processSignatureName, ["pid": 10],
            source: FakeSystemSource {
                $0.details[10] = ["pbi_pid": 10, "pbi_uid": 501, "proc_pidpath": "/Applications/Alpha.app/Contents/MacOS/Alpha"]
                $0.signatures[10] = signature
            })
    }

    private static let identity: Value = ["identifier": "com.example.alpha", "teamid": "INVENTED00", "flags": 0x10000]

    @Test("A signature Apple's certificates back is given in words, with the process named and no notice")
    func signature() async {
        let result = await signatureResult([
            "SecCodeCheckValidity": 0, "SecCodeCheckValidity(anchor apple)": -67050,
            "SecCodeCheckValidity(anchor apple generic)": 0, "SecCodeCopySigningInformation": Self.identity,
        ])
        #expect(result.text.hasPrefix("{"))
        #expect(result.json["process_name"]?.stringValue == "Alpha")
        #expect(result.json["SecCodeCopySigningInformation"]?.objectValue?["teamid"]?.stringValue == "INVENTED00")
        #expect(meaning(result, "SecCodeCopySigningInformation.flags", "65536") == "hardened runtime")
        #expect(meaning(result, "SecCodeCheckValidity", "0")?.contains("revocation was not checked") == true)
        #expect(meaning(result, "SecCodeCheckValidity(anchor apple)", "-67050") == "not signed by Apple")
        #expect(result.objects == [TouchedObject(name: "Alpha", identifier: "10")])
    }

    @Test("A signature that is replaced, self-made or absent is announced before the data")
    func doubtfulSignatures() async {
        let replaced = await signatureResult(["SecCodeCheckValidity": -67034, "SecCodeCopySigningInformation": Self.identity])
        #expect(replaced.text.hasPrefix("macOS does not confirm this signature for the running program"))
        let selfMade = await signatureResult([
            "SecCodeCheckValidity": 0, "SecCodeCheckValidity(anchor apple)": -67050,
            "SecCodeCheckValidity(anchor apple generic)": -67050, "SecCodeCopySigningInformation": Self.identity,
        ])
        #expect(selfMade.text.hasPrefix("No certificate issued by Apple backs this signature"))
        let unsigned = await signatureResult(["SecCodeCheckValidity": -67062, "SecCodeCopySigningInformation": [:]])
        #expect(unsigned.text.hasPrefix("The program's file on disk is not signed. If it was replaced"))
        let borrowedTeam = await signatureResult([
            "SecCodeCheckValidity": 0, "SecCodeCheckValidity(anchor apple)": -67050,
            "SecCodeCheckValidity(anchor apple generic)": 0,
            "SecCodeCheckValidity(certificate names the team)": -67050, "SecCodeCopySigningInformation": Self.identity,
        ])
        #expect(borrowedTeam.text.hasPrefix("The certificate does not confirm the team"))
        let undecided = await signatureResult([
            "SecCodeCheckValidity": 0, "SecCodeCheckValidity(anchor apple generic)": -67034,
            "SecCodeCopySigningInformation": Self.identity,
        ])
        #expect(undecided.text.hasPrefix("Whether Apple issued the certificate could not be checked"))
        #expect(!unsigned.isError)
    }

    @Test("A signature macOS does not give is an error that names the process and what the user can allow")
    func unreadableSignature() async {
        let result = await signatureResult(nil)
        #expect(result.isError)
        #expect(result.text.contains("Alpha (pid 10)"))
        #expect(result.text.contains("Files & Folders"))
        let absent = await call(ToolCatalog.processSignatureName, ["pid": 13], source: machine)
        #expect(absent.text.contains("No process with pid 13"))
    }

    @Test("A process says whether its program was built for Intel or Apple silicon")
    func processorType() {
        #expect(FieldGuide.meaningsByField["p_cputype"]?(16_777_223)?.contains("Intel") == true)
        #expect(FieldGuide.meaningsByField["p_cputype"]?(16_777_228)?.contains("Apple silicon") == true)
        #expect(FieldGuide.meaningsByField["p_cputype"]?(1) == nil)
    }
}
