import Darwin
import Foundation

extension DarwinSystemSource {

    private static let host = mach_host_self()

    public func machine() throws -> Record {
        var record: Record = [:]
        record["kern.osproductversion"] = .string(try SystemCalls.sysctlString("kern.osproductversion"))
        record["kern.osversion"] = .string(try SystemCalls.sysctlString("kern.osversion"))
        let boot = try SystemCalls.sysctlStructure("kern.boottime", initial: timeval())
        record["kern.boottime"] = .string(
            NativeFields.timestamp(
                Date(timeIntervalSince1970: TimeInterval(boot.tv_sec) + TimeInterval(boot.tv_usec) / 1_000_000)))
        record["machdep.cpu.brand_string"] = .orFailure {
            .string(try SystemCalls.sysctlString("machdep.cpu.brand_string"))
        }
        for name in ["hw.product", "hw.target"] {
            record[name] = .orFailure { .string(try SystemCalls.sysctlString(name)) }
        }
        record["hw.logicalcpu"] = .int(Int(try SystemCalls.sysctlInteger("hw.logicalcpu") as Int32))
        record["hw.memsize"] = NativeFields.integerValue(try SystemCalls.sysctlInteger("hw.memsize") as UInt64)
        record["hw.perflevel"] = .orFailure {
            let count: Int32 = try SystemCalls.sysctlInteger("hw.nperflevels")
            return .array(
                try (0..<count).map { level in
                    let name = "hw.perflevel\(level).name"
                    let cores = "hw.perflevel\(level).logicalcpu"
                    return .object([
                        name: .string(try SystemCalls.sysctlString(name)),
                        cores: .int(Int(try SystemCalls.sysctlInteger(cores) as Int32)),
                    ])
                })
        }
        record["host_processor_info"] = .array(try coreTicks())
        record["host_statistics64"] = .object(try virtualMemory())
        var pageSize: vm_size_t = 0
        let pageStatus = host_page_size(Self.host, &pageSize)
        guard pageStatus == KERN_SUCCESS else {
            throw SystemSourceError.callFailed(function: "host_page_size", code: pageStatus)
        }
        record["host_page_size"] = .int(Int(pageSize))
        let usage = try SystemCalls.sysctlStructure("vm.swapusage", initial: xsw_usage())
        record["vm.swapusage"] = .object(NativeFields.record(of: usage))
        record["kern.memorystatus_vm_pressure_level"] = .orFailure {
            .int(Int(try SystemCalls.sysctlInteger("kern.memorystatus_vm_pressure_level") as Int32))
        }
        record["getloadavg"] = .orFailure {
            var averages = [Double](repeating: 0, count: 3)
            guard getloadavg(&averages, 3) == 3 else {
                throw SystemSourceError.callFailed(function: "getloadavg", code: -1)
            }
            return .array(averages.map(Value.double))
        }
        return record
    }

    private func coreTicks() throws -> [Value] {
        var coreCount: natural_t = 0
        var information: processor_info_array_t?
        var informationCount: mach_msg_type_number_t = 0
        let status = host_processor_info(
            Self.host, PROCESSOR_CPU_LOAD_INFO, &coreCount, &information, &informationCount)
        guard status == KERN_SUCCESS, let information else {
            throw SystemSourceError.callFailed(function: "host_processor_info", code: status)
        }
        defer {
            vm_deallocate(
                mach_task_self_, vm_address_t(bitPattern: information),
                vm_size_t(informationCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let statesPerCore = Int(CPU_STATE_MAX)
        guard Int(informationCount) >= Int(coreCount) * statesPerCore else {
            throw SystemSourceError.unexpectedShape(function: "host_processor_info")
        }
        return (0..<Int(coreCount)).map { core in
            func ticks(_ state: Int32) -> Value {
                .int(Int(UInt32(bitPattern: information[core * statesPerCore + Int(state)])))
            }
            return .object([
                "CPU_STATE_USER": ticks(CPU_STATE_USER), "CPU_STATE_SYSTEM": ticks(CPU_STATE_SYSTEM),
                "CPU_STATE_IDLE": ticks(CPU_STATE_IDLE), "CPU_STATE_NICE": ticks(CPU_STATE_NICE),
            ])
        }
    }

    private func virtualMemory() throws -> Record {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(Self.host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else {
            throw SystemSourceError.callFailed(function: "host_statistics64", code: status)
        }
        return NativeFields.record(of: statistics)
    }

    public func networkInterfaces() throws -> [Record] {
        let addresses = try interfaceAddresses()
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else {
            throw SystemSourceError.callFailed(function: "sysctl(NET_RT_IFLIST2)", code: errno)
        }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else {
            throw SystemSourceError.callFailed(function: "sysctl(NET_RT_IFLIST2)", code: errno)
        }

        var interfaces: [Record] = []
        var offset = 0
        while offset + MemoryLayout<if_msghdr>.size <= length {
            let header = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self) }
            let messageLength = Int(header.ifm_msglen)
            guard messageLength > 0, offset + messageLength <= length else { break }
            defer { offset += messageLength }

            guard Int32(header.ifm_type) == RTM_IFINFO2,
                messageLength >= MemoryLayout<if_msghdr2>.size
            else { continue }
            let message = buffer.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
            }
            var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
            guard if_indextoname(UInt32(message.ifm_index), &nameBuffer) != nil else { continue }
            let name = SystemCalls.string(fromCChars: nameBuffer)
            guard let data = try interfaceData(index: message.ifm_index) else { continue }
            var record = NativeFields.record(of: message)
            record["ifm_data"] = nil
            record[Field.interfaceData] = .object(NativeFields.record(of: data))
            record[Field.interfaceName] = .string(name)
            record[Field.interfaceAddresses] = .array((addresses[name] ?? []).map(Value.string))
            interfaces.append(record)
        }
        return interfaces
    }

    private func interfaceData(index: UInt16) throws -> if_data64? {
        var mib: [Int32] = [
            CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(index), IFDATA_GENERAL,
        ]
        var entry = ifmibdata()
        var length = MemoryLayout<ifmibdata>.size
        guard sysctl(&mib, UInt32(mib.count), &entry, &length, nil, 0) == 0 else {
            if errno == ENOENT { return nil }
            throw SystemSourceError.callFailed(function: "sysctl(IFMIB_IFDATA)", code: errno)
        }
        return entry.ifmd_data
    }

    private func interfaceAddresses() throws -> [String: [String]] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else {
            throw SystemSourceError.callFailed(function: "getifaddrs", code: errno)
        }
        defer { freeifaddrs(list) }

        var byName: [String: [String]] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = list
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr,
                address.pointee.sa_family == UInt8(AF_INET)
                    || address.pointee.sa_family == UInt8(AF_INET6)
            else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard
                getnameinfo(
                    address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil,
                    0, NI_NUMERICHOST) == 0
            else { continue }
            byName[String(cString: entry.pointee.ifa_name), default: []].append(
                SystemCalls.string(fromCChars: host))
        }
        return byName
    }

    public func volumes() throws -> [Record] {
        let counted = getfsstat(nil, 0, MNT_NOWAIT)
        guard counted > 0 else {
            throw SystemSourceError.callFailed(function: "getfsstat", code: errno)
        }
        var entries = Array<statfs>(repeating: statfs(), count: Int(counted) + 8)
        let filled = getfsstat(
            &entries, Int32(entries.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        guard filled > 0 else {
            throw SystemSourceError.callFailed(function: "getfsstat", code: errno)
        }
        return entries.prefix(Int(filled)).map { NativeFields.record(of: $0) }
    }
}
