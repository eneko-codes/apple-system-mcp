import Darwin
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Security

enum FieldGuide {

    static func explaining(_ record: Record) -> Record {
        var units: [String: Set<String>] = [:]
        var meanings: [String: Record] = [:]
        visit(.object(record), within: nil) { container, field, value in
            for name in [container.map { "\($0).\(field)" }, field].compactMap({ $0 }) {
                if let unit = unitsByField[name] { units[unit, default: []].insert(name) }
                if let code = code(value), let meaning = meaningsByField[name]?(code) {
                    meanings[name, default: [:]][String(code)] = .string(meaning)
                }
            }
        }
        var explained = record
        if !units.isEmpty {
            explained["units"] = .object(units.mapValues { .array($0.sorted().map(Value.string)) })
        }
        if !meanings.isEmpty { explained["meanings"] = .object(meanings.mapValues(Value.object)) }
        return explained
    }

    private static func visit(
        _ value: Value, within container: String?, _ body: (String?, String, Value) -> Void
    ) {
        switch value {
        case .object(let fields):
            for (field, entry) in fields where !entry.isNull {
                body(container, field, entry)
                visit(entry, within: container ?? field, body)
            }
        case .array(let entries):
            for entry in entries { visit(entry, within: container, body) }
        default:
            break
        }
    }

    private static func code(_ value: Value) -> Int? {
        if case .double(let number) = value { return Int(exactly: number) }
        if case .int(let number) = value { return number }
        return nil
    }

    private static let machTicks = "Mach ticks (nanoseconds = ticks × numer / denom of mach_timebase_info)"

    static let unitsByField: [String: String] = {
        let fields: [String: [String]] = [
            machTicks: [
                "mach_continuous_time", "pti_total_user", "pti_total_system", "pti_threads_user",
                "pti_threads_system", "ri_user_time", "ri_system_time", "ri_proc_start_abstime",
                "ri_proc_exit_abstime", "ri_child_user_time", "ri_child_system_time",
                "ri_child_elapsed_abstime", "ri_cpu_time_qos_default", "ri_cpu_time_qos_maintenance",
                "ri_cpu_time_qos_background", "ri_cpu_time_qos_utility", "ri_cpu_time_qos_legacy",
                "ri_cpu_time_qos_user_initiated", "ri_cpu_time_qos_user_interactive",
                "ri_billed_system_time", "ri_serviced_system_time", "ri_runnable_time", "ri_user_ptime",
                "ri_system_ptime", "ri_secure_time_in_system", "ri_secure_ptime_in_system",
                "ri_page_wait_time_mach",
            ],
            "bytes": [
                "pti_virtual_size", "pti_resident_size", "ri_wired_size", "ri_resident_size",
                "ri_phys_footprint", "ri_lifetime_max_phys_footprint", "ri_interval_max_phys_footprint",
                "ri_diskio_bytesread", "ri_diskio_byteswritten", "ri_logical_writes",
                "ri_neural_footprint", "ri_lifetime_max_neural_footprint",
                "ri_interval_max_neural_footprint", "ri_conclave_footprint", "hw.memsize",
                "host_page_size", "xsu_total", "xsu_avail", "xsu_used", "xsu_pagesize",
                "compressed_tag_storage_bytes", "ifi_ibytes", "ifi_obytes", "ifi_mtu", "f_bsize",
                "f_iosize", "Bytes (Read)", "Bytes (Write)",
            ],
            "nanojoules": ["ri_energy_nj", "ri_penergy_nj", "ri_billed_energy", "ri_serviced_energy"],
            "seconds since 1970 UTC": ["pbi_start_tvsec", "tv_sec"],
            "microseconds after tv_sec": ["tv_usec"],
            "microseconds after pbi_start_tvsec": ["pbi_start_tvusec"],
            "pages of host_page_size bytes": [
                "free_count", "active_count", "inactive_count", "wire_count", "purgeable_count",
                "speculative_count", "compressor_page_count", "throttled_count", "external_page_count",
                "internal_page_count", "total_uncompressed_pages_in_compressor", "swapped_count",
                "swap_count", "max_mem_count", "zero_fill_count", "reactivations", "pageins", "pageouts",
                "purges", "decompressions", "compressions", "swapins", "swapouts",
                "total_tag_storage_pages", "nontag_pageable_tag_storage_pages",
                "nontag_wired_tag_storage_pages", "free_tag_storage_pages",
                "tag_storing_tag_storage_pages", "total_tagged_pages", "resident_tagged_pages",
                "compressed_tagged_pages", "tagged_compressions", "tagged_decompressions",
                "speculative_pages_created", "speculative_pages_activated",
                "empty_tag_storing_tag_storage_pages", "executable_count", "shared_region_count",
                "boot_stolen_count", "secluded_count", "active_internal_count",
                "inactive_internal_count", "active_external_count", "inactive_external_count",
                "purgeable_pageable_count", "purgeable_wired_count", "background_internal_count",
                "background_external_count", "donated_count", "realtime_count",
            ],
            "scheduler ticks since boot, 32-bit and wrapping": [
                "CPU_STATE_USER", "CPU_STATE_SYSTEM", "CPU_STATE_IDLE", "CPU_STATE_NICE",
            ],
            "processes in the run queue, averaged over 1, 5 and 15 minutes": ["getloadavg"],
            "blocks of f_bsize bytes": ["f_blocks", "f_bfree", "f_bavail"],
            "bits per second": ["ifi_baudrate"],
            "nanoseconds": [
                "Total Time (Read)", "Total Time (Write)", "Latency Time (Read)", "Latency Time (Write)",
            ],
            "seconds": ["IOPSGetTimeRemainingEstimate", kIOPMAssertionTimeoutKey as String],
            "minutes": [kIOPSTimeToEmptyKey, kIOPSTimeToFullChargeKey],
            "millivolts": ["IOPSGetPowerSourceDescription.\(kIOPSVoltageKey)"],
            "milliamps": [
                "IOPSGetPowerSourceDescription.\(kIOPSCurrentKey)",
                "IOPSCopyExternalPowerAdapterDetails.\(kIOPSPowerAdapterCurrentKey)",
            ],
            "watts": ["IOPSCopyExternalPowerAdapterDetails.\(kIOPSPowerAdapterWattsKey)"],
            "percent for a built-in battery; a UPS may use mAh": [
                kIOPSCurrentCapacityKey, kIOPSMaxCapacityKey,
            ],
            "the power source's own capacity unit, usually percent or mAh": [
                kIOPSDesignCapacityKey, kIOPSNominalCapacityKey,
            ],
            "degrees Celsius": ["IOPSGetPowerSourceDescription.\(kIOPSTemperatureKey)"],
            "percent of the maximum": ["CPU_Speed_Limit", "CPU_Scheduler_Limit"],
        ]
        return Dictionary(uniqueKeysWithValues: fields.flatMap { unit, names in names.map { ($0, unit) } })
    }()

    static let meaningsByField: [String: @Sendable (Int) -> String?] = [
        "pbi_status": processStatus, "pbsi_status": processStatus,
        "pbi_flags": processFlags, "pbsi_flags": processFlags,
        "e_tdev": { UInt32(exactly: $0) == .max ? "no controlling terminal" : nil },
        "p_cputype": {
            [
                Int(CPU_TYPE_X86_64): "runs its Intel (x86_64) code, through Rosetta on Apple silicon",
                Int(CPU_TYPE_ARM64): "runs its Apple silicon (arm64) code",
            ][$0]
        },
        SignatureCheck.running: {
            securityMessage($0, success: "the running program matches its valid signature; revocation was not checked")
        },
        SignatureCheck.apple: { securityMessage($0, success: "signed by Apple", unmet: "not signed by Apple") },
        SignatureCheck.appleIssued: {
            securityMessage(
                $0, success: "signed by Apple or with a certificate Apple issued",
                unmet: "not signed with a certificate Apple issued")
        },
        SignatureCheck.team: {
            securityMessage(
                $0, success: "Apple's certificate confirms the team", unmet: "the certificate does not confirm the team")
        },
        "SecCodeCopySigningInformation.\(kSecCodeInfoFlags)": signatureFlags,
        "soi_kind": { [SOCKINFO_IN: "internet socket", SOCKINFO_TCP: "TCP socket"][$0] },
        "soi_family": { [Int(AF_INET): "IPv4", Int(AF_INET6): "IPv6"][$0] },
        "soi_type": { [Int(SOCK_STREAM): "stream", Int(SOCK_DGRAM): "datagram"][$0] },
        "soi_protocol": { [Int(IPPROTO_TCP): "TCP", Int(IPPROTO_UDP): "UDP"][$0] },
        "insi_vflag": { flags($0, [(INI_IPV4, "IPv4"), (INI_IPV6, "IPv6")]) },
        "ifm_flags": interfaceFlags,
        "ifi_type": interfaceType,
        "f_flags": mountFlags,
        "kern.memorystatus_vm_pressure_level": { [1: "normal", 2: "warning", 4: "critical"][$0] },
        "IOPMGetThermalWarningLevel": {
            [
                Int(kIOPMThermalLevelNormal): "normal",
                Int(kIOPMThermalLevelDanger): "danger: thermal pressure may slow the system",
                Int(kIOPMThermalLevelWarning): "danger: thermal pressure may slow the system",
                Int(kIOPMThermalLevelCritical): "crisis: heat may shut the system down",
            ][$0]
        },
        "IOPSGetTimeRemainingEstimate": {
            [-1: "still being calculated", -2: "no limit: on external power"][$0]
        },
        "IOPMCopyBatteryInfo.\(kIOBatteryFlagsKey)": {
            flags($0, [
                (Int32(kIOBatteryChargerConnect), "charger connected"), (Int32(kIOBatteryCharge), "charging"),
                (Int32(kIOBatteryInstalled), "battery installed"),
            ])
        },
        kIOPSTimeToEmptyKey: { [-1: "still being calculated"][$0] },
        kIOPSTimeToFullChargeKey: { [-1: "still being calculated"][$0] },
        kIOPMAssertionLevelKey as String: {
            [Int(kIOPMAssertionLevelOff): "off", Int(kIOPMAssertionLevelOn): "on"][$0]
        },
    ]

    @Sendable private static func processStatus(_ code: Int) -> String? {
        [
            Int(SIDL): "being created", Int(SRUN): "runnable", Int(SSLEEP): "sleeping",
            Int(SSTOP): "stopped or being debugged", Int(SZOMB): "exited, not yet collected by its parent",
        ][code]
    }

    @Sendable private static func processFlags(_ code: Int) -> String? {
        let whenResourcesRunOut: (Int32, String) =
            switch Int32(truncatingIfNeeded: code) & PROC_FLAG_PC_MASK {
            case PROC_FLAG_PC_THROTTLE: (PROC_FLAG_PC_MASK, "to be throttled if resources run out")
            case PROC_FLAG_PC_SUSP: (PROC_FLAG_PC_MASK, "to be suspended if resources run out")
            default: (PROC_FLAG_PC_MASK, "to be terminated if resources run out")
            }
        return flags(code, [
            (PROC_FLAG_SYSTEM, "system process"), (PROC_FLAG_TRACED, "being traced"),
            (PROC_FLAG_INEXIT, "exiting"),
            (PROC_FLAG_PPWAIT, "its parent waits for it"), (PROC_FLAG_CTTY, "has a control terminal device"),
            (PROC_FLAG_THCWD, "a thread has its own working directory"), whenResourcesRunOut,
            (PROC_FLAG_LP64, "64-bit"),
            (PROC_FLAG_SLEADER, "session leader"), (PROC_FLAG_CONTROLT, "has a controlling terminal"),
            (PROC_FLAG_PA_THROTTLE, "throttled for lack of resources"),
            (PROC_FLAG_PA_SUSP, "suspended for lack of resources"),
            (PROC_FLAG_PSUGID, "changed privileges since it was executed"), (PROC_FLAG_EXEC, "has called exec"),
        ])
    }

    static func securityMessage(_ code: Int, success: String, unmet: String? = nil) -> String? {
        if code == Int(errSecSuccess) { return success }
        if code == Int(errSecCSReqFailed), let unmet { return unmet }
        return Int32(exactly: code).flatMap { SecCopyErrorMessageString($0, nil) as String? }
    }

    @Sendable private static func signatureFlags(_ code: Int) -> String? {
        let names: [(SecCodeSignatureFlags, String)] = [
            (.host, "may host other code"), (.adhoc, "ad hoc: signed by nobody"),
            (.forceHard, "refuses what would invalidate it"), (.forceKill, "killed if it becomes invalid"),
            (.forceExpiration, "certificate expiry is checked"), (.restrict, "restricted library loading"),
            (.enforcement, "code signing enforced"), (.libraryValidation, "library validation"),
            (.runtime, "hardened runtime"), (.linkerSigned, "signed by the linker"),
        ]
        return flags(code, names.map { (Int32(bitPattern: $0.0.rawValue), $0.1) })
    }

    @Sendable private static func interfaceFlags(_ code: Int) -> String? {
        flags(code, [
            (IFF_UP, "up"), (IFF_BROADCAST, "broadcast"), (IFF_LOOPBACK, "loopback"),
            (IFF_POINTOPOINT, "point-to-point"), (IFF_RUNNING, "running"), (IFF_NOARP, "no ARP"),
            (IFF_PROMISC, "promiscuous"), (IFF_ALLMULTI, "receives all multicast"),
            (IFF_SIMPLEX, "simplex"), (IFF_DEBUG, "debugging"), (IFF_NOTRAILERS, "no trailers"),
            (IFF_OACTIVE, "transmitting"), (IFF_LINK0, "link flag 0"), (IFF_LINK1, "link flag 1"),
            (IFF_LINK2, "link flag 2"), (IFF_MULTICAST, "multicast"),
        ])
    }

    @Sendable private static func interfaceType(_ code: Int) -> String? {
        [
            Int(IFT_OTHER): "other", Int(IFT_ETHER): "Ethernet or Wi-Fi", Int(IFT_PPP): "PPP",
            Int(IFT_LOOP): "loopback", Int(IFT_GIF): "generic tunnel", Int(IFT_STF): "6to4 tunnel",
            Int(IFT_L2VLAN): "VLAN", Int(IFT_IEEE8023ADLAG): "link aggregate",
            Int(IFT_IEEE1394): "FireWire", Int(IFT_BRIDGE): "bridge", Int(IFT_CELLULAR): "cellular",
        ][code]
    }

    @Sendable private static func mountFlags(_ code: Int) -> String? {
        flags(code, [
            (MNT_RDONLY, "read-only"), (MNT_SYNCHRONOUS, "synchronous writes"), (MNT_NOEXEC, "no execution"),
            (MNT_NOSUID, "no setuid"), (MNT_NODEV, "no device files"), (MNT_UNION, "union"),
            (MNT_ASYNC, "asynchronous writes"), (MNT_CPROTECT, "content protection"),
            (MNT_EXPORTED, "exported"), (MNT_REMOVABLE, "removable"), (MNT_QUARANTINE, "quarantined"),
            (MNT_LOCAL, "local"), (MNT_QUOTA, "quotas"), (MNT_ROOTFS, "root file system"),
            (MNT_DONTBROWSE, "hidden from browsing"), (MNT_IGNORE_OWNERSHIP, "ownership ignored"),
            (MNT_AUTOMOUNTED, "automounted"), (MNT_JOURNALED, "journaled"),
            (MNT_NOUSERXATTR, "no user extended attributes"), (MNT_DEFWRITE, "deferred writes"),
            (MNT_NOATIME, "access times not updated"), (MNT_SNAPSHOT, "snapshot"),
            (MNT_DOVOLFS, "volfs"), (MNT_MULTILABEL, "individual MAC labels"),
            (MNT_NOFOLLOW, "symbolic links not followed at the mount point"),
            (Int32(bitPattern: UInt32(MNT_STRICTATIME)), "access times strictly updated"),
        ])
    }

    private static func flags(_ code: Int, _ names: [(Int32, String)]) -> String? {
        let bits = UInt32(truncatingIfNeeded: code)
        let set = names.filter { bits & UInt32(bitPattern: $0.0) != 0 }
        let unnamed = set.reduce(bits) { $0 & ~UInt32(bitPattern: $1.0) }
        let words = set.map(\.1) + (unnamed == 0 ? [] : ["other bits 0x" + String(unnamed, radix: 16)])
        return words.isEmpty ? nil : words.joined(separator: ", ")
    }
}
