import Darwin
import Foundation
import Security
import Testing

@testable import SystemMCPCore

@Suite("Darwin source, own process and machine totals only")
struct DarwinSelfTests {
    private let source = DarwinSystemSource()

    @Test("This process describes itself under the header names, with Mach-tick counters that grow")
    func ownDetail() throws {
        let pid = Int(getpid())
        let before = try #require(try source.processDetail(pid: getpid()))
        #expect(before["pbi_pid"]?.intValue == pid)
        #expect(before["pbi_uid"]?.intValue == Int(getuid()))
        #expect(before["proc_pidpath"]?.stringValue?.hasPrefix("/") == true)
        #expect((before["ri_phys_footprint"]?.intValue ?? 0) > 0)
        #expect((before["pti_threadnum"]?.intValue ?? 0) >= 1)
        #expect((before["PROC_PIDLISTFDS_count"]?.intValue ?? 0) >= 3)
        #expect(before["pvi_cdir.vip_path"]?.stringValue?.hasPrefix("/") == true)
        #expect(before["pbi_comm"]?.stringValue?.isEmpty == false)
        #expect(before["p_cputype"]?.intValue == Int(CPU_TYPE_ARM64))

        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var sink = 0.0
        while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 300_000_000 { sink += 1.0001 }
        #expect(sink > 0)
        let after = try #require(try source.processDetail(pid: getpid()))

        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        func processorTime(_ record: Record) -> Int {
            (record["ri_user_time"]?.intValue ?? 0) + (record["ri_system_time"]?.intValue ?? 0)
        }
        let ticks = processorTime(after) - processorTime(before)
        let nanoseconds = ticks * Int(timebase.numer) / Int(timebase.denom)
        #expect(nanoseconds >= 250_000_000, "\(nanoseconds) ns for 300 ms of CPU")
    }

    @Test("The reading carries the Mach clock and the timebase that converts ticks")
    func reading() throws {
        let reading = source.reading()
        #expect((reading["mach_continuous_time"]?.intValue ?? 0) > 0)
        let timebase = try #require(reading["mach_timebase_info"]?.objectValue)
        #expect((timebase["denom"]?.intValue ?? 0) > 0)
        #expect(reading["timestamp"]?.stringValue?.hasPrefix("20") == true)
    }

    @Test("The test process has no children, and that is not an error")
    func ownChildren() throws {
        #expect(try source.childProcessIdentifiers(of: getpid()).isEmpty)
    }

    @Test("Every unit and meaning is given for a member the system structures really have")
    func guideNamesRealMembers() {
        let structures: [Record] = [
            NativeFields.record(of: proc_bsdinfo()), NativeFields.record(of: proc_bsdshortinfo()),
            NativeFields.record(of: proc_taskinfo()), NativeFields.record(of: rusage_info_v6()),
            NativeFields.record(of: vm_statistics64()), NativeFields.record(of: xsw_usage()),
            NativeFields.record(of: if_msghdr2()), NativeFields.record(of: if_data64()),
            NativeFields.record(of: statfs()),
        ]
        let members = Set(structures.flatMap(\.keys))
        let prefixes = ["pbi_", "pbsi_", "pti_", "ri_", "xsu_", "ifi_", "ifm_", "f_"]
        let named = Set(FieldGuide.unitsByField.keys).union(FieldGuide.meaningsByField.keys)
        let structured = named.filter { name in
            prefixes.contains(where: name.hasPrefix)
                || (name.hasSuffix("_count") && name != "PROC_PIDLISTFDS_count")
        }
        #expect(structured.count > 40)
        #expect(structured.subtracting(members).isEmpty, "\(structured.subtracting(members))")
        let statistics = Set(NativeFields.record(of: vm_statistics64()).keys)
        let events: Set<String> = ["faults", "cow_faults", "lookups", "hits", "phantom_ghosts_found", "phantom_ghosts_added"]
        #expect(statistics.subtracting(events).subtracting(FieldGuide.unitsByField.keys).isEmpty)
        let measured = members.filter { ($0.hasPrefix("ri_") || $0.hasPrefix("pti_")) && $0.contains("time") }
        #expect(measured.subtracting(FieldGuide.unitsByField.keys).isEmpty, "\(measured)")
    }

    @Test("A pid that cannot exist is reported as gone, not as an error")
    func absentProcess() throws {
        #expect(try source.processDetail(pid: 2_000_000_000) == nil)
    }

    @Test("This process can read its own arguments and resolve its user")
    func ownArguments() throws {
        #expect(try #require(try source.arguments(pid: getpid())).isEmpty == false)
        #expect(source.userName(userID: getuid()) != nil)
        #expect(source.processName(pid: getpid())?.isEmpty == false)
        #expect(source.processName(pid: 2_000_000_000) == nil)
    }

    @Test("Sockets this process opens are decoded under the header names")
    func ownSockets() throws {
        let tcp = try openLoopbackSocket(type: SOCK_STREAM, listening: true)
        let udp = try openLoopbackSocket(type: SOCK_DGRAM, listening: false)
        defer {
            close(tcp.descriptor)
            close(udp.descriptor)
        }
        let sockets = source.sockets(ofProcess: getpid())
        let tcpRecord = try #require(
            sockets.first { $0[Field.socketProtocol]?.intValue == Int(IPPROTO_TCP) && $0[Field.localPort]?.intValue == tcp.port })
        #expect(tcpRecord[Field.tcpState]?.intValue == Int(TSI_S_LISTEN))
        #expect(tcpRecord["tcpsi_state_name"]?.stringValue == "TSI_S_LISTEN")
        #expect(tcpRecord["insi_laddr"]?.stringValue == "127.0.0.1")
        #expect(tcpRecord[Field.socketOwner]?.intValue == Int(getpid()))

        let udpRecord = try #require(
            sockets.first { $0[Field.socketProtocol]?.intValue == Int(IPPROTO_UDP) && $0[Field.localPort]?.intValue == udp.port })
        #expect(udpRecord[Field.tcpState] == nil)
        #expect(udpRecord[Field.remotePort]?.intValue == 0)
    }

    private func openLoopbackSocket(type: Int32, listening: Bool) throws -> (descriptor: Int32, port: Int) {
        let descriptor = socket(AF_INET, type, 0)
        try #require(descriptor >= 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try #require(bound == 0)
        if listening { try #require(listen(descriptor, 4) == 0) }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        return (descriptor, Int(UInt16(bigEndian: local.sin_port)))
    }

    @Test("The kernel's TCP state numbers map to the header constants, and a surprise stays visible")
    func tcpStates() {
        #expect(DarwinSystemSource.tcpStateName(1) == "TSI_S_LISTEN")
        #expect(DarwinSystemSource.tcpStateName(4) == "TSI_S_ESTABLISHED")
        #expect(DarwinSystemSource.tcpStateName(10) == "TSI_S_TIME_WAIT")
        #expect(DarwinSystemSource.tcpStateName(99) == "UNKNOWN(99)")
    }

    @Test("The machine totals use the system's names and cover every core")
    func machineTotals() throws {
        let machine = try source.machine()
        let logical: Int32 = try SystemCalls.sysctlInteger("hw.logicalcpu")
        #expect(machine["hw.logicalcpu"]?.intValue == Int(logical))
        #expect(machine["host_processor_info"]?.arrayValue?.count == Int(logical))
        let statistics = try #require(machine["host_statistics64"]?.objectValue)
        #expect((statistics["free_count"]?.intValue ?? 0) > 0)
        #expect(statistics["compressor_page_count"] != nil)
        let pageSize = try #require(machine["host_page_size"]?.intValue)
        #expect(pageSize == 4096 || pageSize == 16384)
        #expect((machine["hw.memsize"]?.intValue ?? 0) > 0)
        #expect(machine["vm.swapusage"]?.objectValue?["xsu_total"] != nil)
        #expect(machine["getloadavg"]?.arrayValue?.count == 3)
        #expect(machine["kern.memorystatus_vm_pressure_level"]?.intValue != nil)
        for name in ["hw.product", "hw.target"] {
            let value = machine[name]?.stringValue ?? ""
            #expect(!value.isEmpty && !value.hasPrefix("not "), "\(name) is not readable")
        }
    }

    @Test("Interface byte counters are whole, not the rounded ones macOS gives through the interface list")
    func interfaceCounters() throws {
        let counters = try source.networkInterfaces().flatMap { interface -> [Int] in
            let data = interface[Field.interfaceData]?.objectValue ?? [:]
            return ["ifi_ibytes", "ifi_obytes"].compactMap { data[$0]?.intValue }.filter { $0 > 0 }
        }
        #expect(!counters.isEmpty)
        #expect(counters.contains { $0 % 1_024 != 0 })
    }

    @Test("Thermal state is one of the four ProcessInfo cases")
    func thermal() throws {
        let state = try source.thermal()["ProcessInfo.thermalState"]?.stringValue
        #expect(["nominal", "fair", "serious", "critical"].contains(state))
        #expect(try source.thermal()["ProcessInfo.isLowPowerModeEnabled"]?.boolValue != nil)
    }

    @Test("This process's own signature is read with its identifier, and without certificates")
    func ownSignature() throws {
        let signature = try source.signature(pid: getpid())
        #expect(signature["SecCodeCheckValidity"]?.intValue != nil)
        let information = try #require(signature["SecCodeCopySigningInformation"]?.objectValue)
        #expect(information["identifier"]?.stringValue?.isEmpty == false)
        #expect(information["flags"]?.intValue != nil)
        #expect(Set(information.keys).isSubset(of: ["identifier", "teamid", "flags"]))
        #expect(throws: SystemSourceError.self) { try source.signature(pid: 2_000_000_000) }
    }

    @Test("A team is only ever placed in a requirement macOS can read, and never as anything but a name")
    func teamRequirement() throws {
        let text = try #require(DarwinSystemSource.requirement(namingTeam: "INVENTED00"))
        var requirement: SecRequirement?
        #expect(SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess)
        for team in ["", "A\" or anchor apple", "ÑANDU"] {
            #expect(DarwinSystemSource.requirement(namingTeam: team) == nil)
        }
    }

    @Test("The keys asked of the configuration store are the ones the tool reads")
    func networkKeys() {
        #expect(DarwinSystemSource.networkGlobalKeys == NetworkStoreKey.globals)
        #expect(DarwinSystemSource.networkServicePatterns == ["State:/Network/Service/[^/]+/DNS", "Setup:/Network/Service/[^/]+"])
    }

    @Test("The thermal state names cover every case")
    func thermalNames() {
        #expect(DarwinSystemSource.thermalStateName(.nominal) == "nominal")
        #expect(DarwinSystemSource.thermalStateName(.critical) == "critical")
    }
}
