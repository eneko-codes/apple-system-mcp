import Darwin
import Foundation

public struct DarwinSystemSource: SystemSource {

    public init() {}

    public func reading() -> Record {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return [
            "timestamp": .string(NativeFields.timestamp(Date())),
            "mach_continuous_time": NativeFields.integerValue(mach_continuous_time()),
            "mach_timebase_info": NativeFields.value(timebase) ?? .null,
        ]
    }

    public func processTable() throws -> [Record] {
        try processIdentifiers().compactMap { shortRecord(of: $0) }
    }

    public func processDetail(pid: Int32) throws -> Record? {
        var basic = proc_bsdinfo()
        let basicSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &basic, basicSize) == basicSize else {
            return shortRecord(of: pid)?.merging(processorType(of: pid)) { current, _ in current }
        }
        var record = NativeFields.record(of: basic)
        record.merge(processorType(of: pid)) { current, _ in current }
        record[Field.executablePath] = executablePath(of: pid).map(Value.string) ?? .null
        record.merge(taskRecords(of: pid)) { current, _ in current }

        var vnode = proc_vnodepathinfo()
        let vnodeSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnode, vnodeSize) == vnodeSize {
            let path = NativeFields.record(of: vnode.pvi_cdir)["vip_path"]
            record["pvi_cdir.vip_path"] = path ?? .null
        }
        let descriptorBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        record["PROC_PIDLISTFDS_count"] =
            descriptorBytes > 0 ? .int(Int(descriptorBytes) / MemoryLayout<proc_fdinfo>.stride) : .null
        return record
    }

    private func processorType(of pid: Int32) -> Record {
        var architecture = proc_archinfo()
        let size = Int32(MemoryLayout<proc_archinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDARCHINFO, 0, &architecture, size) == size else { return [:] }
        return ["p_cputype": .int(Int(architecture.p_cputype))]
    }

    public func childProcessIdentifiers(of pid: Int32) throws -> [Int32] {
        let counted = proc_listchildpids(pid, nil, 0)
        guard counted > 0 else {
            throw SystemSourceError.callFailed(function: "proc_listchildpids", code: errno)
        }
        let capacity = Int(counted) + 16
        var children = [pid_t](repeating: 0, count: capacity)
        errno = 0
        let filled = proc_listchildpids(pid, &children, Int32(capacity * MemoryLayout<pid_t>.size))
        guard filled > 0 || errno == 0 else {
            throw SystemSourceError.callFailed(function: "proc_listchildpids", code: errno)
        }
        return Array(children.prefix(Int(filled))).filter { $0 > 0 }
    }

    public func arguments(pid: Int32) throws -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var length = 0
        guard sysctl(&mib, 3, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 3, &buffer, &length, nil, 0) == 0 else { return nil }
        return ProcessArguments.parse(Array(buffer.prefix(length)))
    }

    public func userName(userID: UInt32) -> String? {
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var scratch = [CChar](repeating: 0, count: 4096)
        guard getpwuid_r(userID, &entry, &scratch, scratch.count, &result) == 0, result != nil,
            let name = entry.pw_name
        else { return nil }
        return String(cString: name)
    }

    public func ownUserID() -> UInt32 { geteuid() }

    public func processName(pid: Int32) -> String? {
        if let path = executablePath(of: pid) {
            let last = URL(fileURLWithPath: path).lastPathComponent
            if !last.isEmpty { return last }
        }
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return NativeFields.record(of: info)[Field.shortName]?.stringValue
    }

    private func processIdentifiers() throws -> [Int32] {
        let counted = proc_listallpids(nil, 0)
        guard counted > 0 else {
            throw SystemSourceError.callFailed(function: "proc_listallpids", code: errno)
        }
        let capacity = Int(counted) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let filled = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size))
        guard filled > 0 else {
            throw SystemSourceError.callFailed(function: "proc_listallpids", code: errno)
        }
        return Array(pids.prefix(Int(filled))).filter { $0 >= 0 }
    }

    private func shortRecord(of pid: Int32) -> Record? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        var record = NativeFields.record(of: info)
        record[Field.executablePath] = executablePath(of: pid).map(Value.string) ?? .null
        record.merge(taskRecords(of: pid, only: Self.listedCounters)) { current, _ in current }
        return record
    }

    static let listedCounters: Set<String> = [
        "pti_resident_size", "pti_virtual_size", "pti_threadnum", Field.totalUser, Field.totalSystem,
        Field.footprint,
    ]

    private func taskRecords(of pid: Int32, only names: Set<String>? = nil) -> Record {
        var record: Record = [:]
        var task = proc_taskinfo()
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize {
            record.merge(NativeFields.record(of: task)) { current, _ in current }
        }
        var counters = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &counters) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        if status == 0 { record.merge(NativeFields.record(of: counters)) { current, _ in current } }
        guard let names else { return record }
        return record.filter { names.contains($0.key) }
    }

    private static let maximumPathBytes = 4 * Int(MAXPATHLEN)

    private func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Self.maximumPathBytes)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return SystemCalls.string(fromCChars: buffer)
    }

    public func sockets(pid: Int32?) throws -> [Record] {
        if let pid { return sockets(ofProcess: pid) }
        var records: [Record] = []
        for pid in try processIdentifiers() {
            records.append(contentsOf: sockets(ofProcess: pid))
        }
        return records
    }

    func sockets(ofProcess pid: Int32) -> [Record] {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }

        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](
            repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let filled = proc_pidinfo(
            pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * stride))
        guard filled > 0 else { return [] }

        var records: [Record] = []
        for descriptor in descriptors.prefix(Int(filled) / stride)
        where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size
            else { continue }
            if var record = Self.socketRecord(from: info.psi) {
                record[Field.socketOwner] = .int(Int(pid))
                record["proc_fd"] = .int(Int(descriptor.proc_fd))
                records.append(record)
            }
        }
        return records
    }

    static func socketRecord(from info: socket_info) -> Record? {
        var record: Record = [
            "soi_kind": .int(Int(info.soi_kind)), "soi_family": .int(Int(info.soi_family)),
            "soi_type": .int(Int(info.soi_type)), Field.socketProtocol: .int(Int(info.soi_protocol)),
        ]
        if info.soi_kind == Int32(SOCKINFO_TCP) {
            let tcp = info.soi_proto.pri_tcp
            record.merge(inSocketRecord(tcp.tcpsi_ini)) { current, _ in current }
            record[Field.tcpState] = .int(Int(tcp.tcpsi_state))
            record["tcpsi_state_name"] = .string(tcpStateName(tcp.tcpsi_state))
            return record
        }
        if info.soi_kind == Int32(SOCKINFO_IN), info.soi_protocol == Int32(IPPROTO_UDP) {
            record.merge(inSocketRecord(info.soi_proto.pri_in)) { current, _ in current }
            return record
        }
        return nil
    }

    private static func inSocketRecord(_ info: in_sockinfo) -> Record {
        [
            "insi_vflag": .int(Int(info.insi_vflag)),
            Field.localPort: .int(port(of: info, local: true)),
            Field.remotePort: .int(port(of: info, local: false)),
            "insi_laddr": .string(address(of: info, local: true)),
            "insi_faddr": .string(address(of: info, local: false)),
        ]
    }

    private static func port(of info: in_sockinfo, local: Bool) -> Int {
        Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: local ? info.insi_lport : info.insi_fport)))
    }

    private static func address(of info: in_sockinfo, local: Bool) -> String {
        if info.insi_vflag & UInt8(INI_IPV6) != 0 {
            var address = local ? info.insi_laddr.ina_6 : info.insi_faddr.ina_6
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count)) != nil else {
                return "?"
            }
            return SystemCalls.string(fromCChars: buffer)
        }
        let raw = local ? info.insi_laddr.ina_46.i46a_addr4.s_addr : info.insi_faddr.ina_46.i46a_addr4.s_addr
        let host = UInt32(bigEndian: raw)
        return "\(host >> 24).\((host >> 16) & 0xff).\((host >> 8) & 0xff).\(host & 0xff)"
    }

    static func tcpStateName(_ state: Int32) -> String {
        switch state {
        case TSI_S_CLOSED: return "TSI_S_CLOSED"
        case TSI_S_LISTEN: return "TSI_S_LISTEN"
        case TSI_S_SYN_SENT: return "TSI_S_SYN_SENT"
        case TSI_S_SYN_RECEIVED: return "TSI_S_SYN_RECEIVED"
        case TSI_S_ESTABLISHED: return "TSI_S_ESTABLISHED"
        case TSI_S__CLOSE_WAIT: return "TSI_S__CLOSE_WAIT"
        case TSI_S_FIN_WAIT_1: return "TSI_S_FIN_WAIT_1"
        case TSI_S_CLOSING: return "TSI_S_CLOSING"
        case TSI_S_LAST_ACK: return "TSI_S_LAST_ACK"
        case TSI_S_FIN_WAIT_2: return "TSI_S_FIN_WAIT_2"
        case TSI_S_TIME_WAIT: return "TSI_S_TIME_WAIT"
        default: return "UNKNOWN(\(state))"
        }
    }
}
