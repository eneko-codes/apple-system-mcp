import Foundation

public enum ToolCatalog {

    public static let statusName = "system_status"
    public static let overviewName = "system_get_overview"
    public static let processesName = "system_list_processes"
    public static let processName = "system_get_process"
    public static let networkName = "system_list_network"
    public static let volumesName = "system_list_volumes"
    public static let connectionsName = "system_list_connections"
    public static let batteryName = "system_get_battery"
    public static let disksName = "system_list_disk_io_statistics"
    public static let adapterName = "system_get_power_adapter"
    public static let assertionsName = "system_list_power_assertions"
    public static let eventsName = "system_list_scheduled_power_events"
    public static let thermalName = "system_get_thermal_state"

    public static let pidRange = 0...10_000_000
    public static let portRange = 1...65_535

    public static let offsetRange = 0...10_000_000
    public static let processLimitRange = 1...60
    public static let defaultProcessLimit = 25
    public static let connectionLimitRange = 1...60
    public static let defaultConnectionLimit = 25
    public static let interfaceLimitRange = 1...30
    public static let defaultInterfaceLimit = 8
    public static let volumeLimitRange = 1...40
    public static let defaultVolumeLimit = 20
    public static let diskLimitRange = 1...30
    public static let defaultDiskLimit = 10
    public static let childLimitRange = 1...400
    public static let defaultChildLimit = 100
    public static let assertionLimitRange = 1...40
    public static let defaultAssertionLimit = 10
    public static let eventLimitRange = 1...100
    public static let defaultEventLimit = 25

    public static let maxCharactersRange = 1...(ToolStandard.longestResult / 2)
    public static let defaultMaxCharacters = ToolStandard.usualPage

    public static let processSortKeys = ["cpu_time", "memory", "name", "pid"]
    public static let socketStates = ["listening", "established", "all"]
    public static let socketProtocols = ["tcp", "udp", "all"]

    public static func all() -> [Tool] {
        [
            status, overview, processes, process, network, volumes, connections, battery, disks,
            adapter, assertions, events, thermal,
        ]
    }

    private static func object(properties: [String: Value], required: [String] = []) -> Value {
        var schema: [String: Value] = [
            "type": .string("object"),
            "properties": .object(properties),
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        schema["additionalProperties"] = .bool(false)
        return .object(schema)
    }

    private static func string(_ description: String) -> Value {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func integer(
        _ description: String, range: ClosedRange<Int>, default def: Int? = nil
    ) -> Value {
        var schema: [String: Value] = [
            "type": .string("integer"), "description": .string(description),
            "minimum": .int(range.lowerBound), "maximum": .int(range.upperBound),
        ]
        if let def { schema["default"] = .int(def) }
        return .object(schema)
    }

    private static func boolean(_ description: String, default def: Bool) -> Value {
        .object([
            "type": .string("boolean"), "description": .string(description),
            "default": .bool(def),
        ])
    }

    private static func choice(_ description: String, _ values: [String], default def: String)
        -> Value
    {
        .object([
            "type": .string("string"), "enum": .array(values.map { .string($0) }),
            "default": .string(def), "description": .string(description),
        ])
    }

    private static func limit(_ things: String, range: ClosedRange<Int>, default def: Int) -> Value {
        integer("Maximum number of \(things) in one page.", range: range, default: def)
    }

    private static let offset = integer(
        "Number of rows to skip. A result that does not hold every row says, in its first lines, the offset to pass for the next page.",
        range: offsetRange, default: 0)

    private static let readOnly = Tool.Annotations(
        readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)

    private static let readingHelp = """
        Every result holds the time of the reading ('timestamp'), the Mach continuous \
        clock at that moment ('mach_continuous_time') and 'mach_timebase_info', which turns \
        Mach ticks into nanoseconds (nanoseconds = ticks * numer / denom). Counters are \
        cumulative and raw; two readings of one counter give a rate.
        """

    static let status = Tool(
        name: statusName,
        title: "System server status",
        description: """
            Checks that this server is running and how much of the machine it can read, with \
            proc_listallpids and proc_pid_rusage. It changes nothing.

            Returns the server version, its path and pid, the macOS version (kern.osproductversion), \
            how many processes it sees and for how many of them macOS lets it read counters.
            """,
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "server")

    static let overview = Tool(
        name: overviewName,
        title: "System overview",
        description: """
            Reads the machine as a whole: sysctl (kern.*, hw.*, vm.swapusage, \
            kern.memorystatus_vm_pressure_level), host_processor_info (PROCESSOR_CPU_LOAD_INFO), \
            host_statistics64 (HOST_VM_INFO64), host_page_size and getloadavg.

            Returns the values under the names of those interfaces: macOS version and build, boot \
            time, chip, core layout, the cumulative scheduler ticks of each core (CPU_STATE_USER, \
            CPU_STATE_SYSTEM, CPU_STATE_IDLE, CPU_STATE_NICE; 32-bit counters that wrap), every \
            vm_statistics64 field in pages, the page size, swap usage, the memory pressure level \
            (1 normal, 2 warning, 4 critical) and the load averages. \(readingHelp)
            """,
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "machine")

    static let processes = Tool(
        name: processesName,
        title: "List processes with counters",
        description: """
            Lists the running processes with proc_listallpids, proc_pidinfo (PROC_PIDT_SHORTBSDINFO, \
            PROC_PIDTASKINFO), proc_pidpath and proc_pid_rusage (RUSAGE_INFO_V6). 'name_contains' \
            (executable name or pbsi_comm), 'user' and 'parent_pid' filter them. CPU, memory and \
            thread counters are readable only for processes of the same user; for the others the \
            pti_* and ri_* fields are absent.

            Returns \(defaultProcessLimit) processes to a page, ordered by 'sort_by', each with the \
            pbsi_* fields, proc_pidpath, process_name (the executable's file name, or pbsi_comm \
            when the path is unreadable), parent_process_name (the same for pbsi_ppid, or null), \
            getpwuid_r (owner name), and the raw counters \
            pti_resident_size, pti_virtual_size, pti_threadnum, pti_total_user, pti_total_system \
            (Mach ticks) and ri_phys_footprint (bytes). \(readingHelp)
            """,
        inputSchema: object(properties: [
            "sort_by": choice(
                "What to order by: 'cpu_time' (pti_total_user + pti_total_system, cumulative since each process started and not its use right now) and 'memory' (ri_phys_footprint) are descending with unreadable processes last, 'name' and 'pid' ascending. Ties go by pid.",
                processSortKeys, default: "cpu_time"),
            "name_contains": string("Only processes whose name contains this text, ignoring case."),
            "user": string("Only processes owned by this user name, or by this numeric uid."),
            "parent_pid": integer("Only the direct children of this process id (pbsi_ppid), from system_list_processes.", range: pidRange),
            "limit": limit("processes", range: processLimitRange, default: defaultProcessLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "process")

    static let process = Tool(
        name: processName,
        title: "Inspect one process",
        description: """
            Reads one process: proc_pidinfo (PROC_PIDTBSDINFO, PROC_PIDTASKINFO, PROC_PIDVNODEPATHINFO, \
            PROC_PIDLISTFDS), proc_pidpath, proc_pid_rusage (RUSAGE_INFO_V6) and proc_listchildpids. \
            For a process of another user or of the system only the pbsi_* fields and the path are \
            readable. With 'include_arguments' it reads KERN_PROCARGS2 and returns the \
            arguments with values that look like secrets masked, best effort and never a \
            guarantee: Authorization and cookie headers, the password of -u or --user, passwords in \
            URLs and query strings, secrets in JSON and in assignments, flags and variables named \
            for a secret, and well-known token formats are replaced with <redacted>, and a secret \
            in any other form is returned as it is. The process environment is never read.

            Returns every pbi_*, pti_* and ri_* field under its header name, process_name and \
            parent_process_name (the executable's file name of the process and of pbi_ppid), the \
            executable path (proc_pidpath), working directory (pvi_cdir.vip_path), the number of open \
            descriptors (PROC_PIDLISTFDS_count), the owner name \
            and a page of child pids in ascending order, each with its process_name. \(readingHelp) \
            The arguments follow as numbered lines in a window of \(defaultMaxCharacters) characters.

            Refuses a pid for which no process exists at the time of the call.
            """,
        inputSchema: object(
            properties: [
                "pid": integer("Process id, from system_list_processes.", range: pidRange),
                "include_arguments": boolean(
                    "Also return the command-line arguments, with likely secrets masked.",
                    default: false),
                "limit": limit("child pids", range: childLimitRange, default: defaultChildLimit),
                "offset": integer(
                    "Number of child pids to skip. A result that does not list every child says, in its first lines, the offset to pass for the next page.",
                    range: offsetRange, default: 0),
                "character_offset": integer(
                    "With include_arguments: number of characters of the argument listing to skip. A result that does not hold all of it says, in its first lines, the value to pass for the rest.",
                    range: offsetRange, default: 0),
                "max_characters": integer(
                    "With include_arguments: the most characters of the argument listing to return.",
                    range: maxCharactersRange, default: defaultMaxCharacters),
            ], required: ["pid"]),
        annotations: readOnly, effect: .read, on: "process")

    static let network = Tool(
        name: networkName,
        title: "Network interfaces and counters",
        description: """
            Lists the network interfaces with sysctl NET_RT_IFLIST2 (if_msghdr2), \
            IFMIB_IFDATA (the 64-bit if_data64) and getifaddrs. The counters are totals for the \
            interface: the system offers no figure per process.

            Returns \(defaultInterfaceLimit) interfaces to a page, in name order, each with every \
            ifm_* field and ifmd_data (ifi_ibytes, ifi_obytes, ifi_ipackets, ifi_opackets, \
            ifi_ierrors, ifi_oerrors, ifi_collisions, ifi_imcasts, ifi_omcasts, ifi_iqdrops, \
            ifi_noproto and the rest of if_data64, cumulative since boot), if_indextoname and the \
            addresses from getifaddrs. \(readingHelp)
            """,
        inputSchema: object(properties: [
            "include_inactive": boolean(
                "Also list interfaces that are down or have no address and no traffic.",
                default: false),
            "limit": limit("interfaces", range: interfaceLimitRange, default: defaultInterfaceLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "network interface")

    static let volumes = Tool(
        name: volumesName,
        title: "Mounted volumes and free space",
        description: """
            Lists the mounted volumes with getfsstat(MNT_NOWAIT), which answers from the kernel's \
            cache and does not wait on a network volume that has stopped answering.

            Returns \(defaultVolumeLimit) volumes to a page, in mount point order, each with every \
            statfs field (f_bsize, f_blocks, f_bfree, f_bavail, f_files, f_ffree, f_flags, \
            f_fstypename, f_mntonname, f_mntfromname and the rest). Sizes are in blocks of f_bsize \
            bytes. f_bavail is what an ordinary process may use, which can differ from what Finder \
            reports because Finder also counts purgeable files. \(readingHelp)
            """,
        inputSchema: object(properties: [
            "include_hidden": boolean("Also list system-internal volumes.", default: false),
            "limit": limit("volumes", range: volumeLimitRange, default: defaultVolumeLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "volume")

    static let connections = Tool(
        name: connectionsName,
        title: "Open TCP and UDP sockets by process",
        description: """
            Lists the open TCP and UDP sockets with proc_pidinfo (PROC_PIDLISTFDS) and proc_pidfdinfo \
            (PROC_PIDFDSOCKETINFO). By default only sockets waiting for traffic: TCP in \
            TSI_S_LISTEN, or UDP bound to a port with no peer. 'state' selects connections in use or all; \
            'pid', 'port' (local or remote) and 'protocol' filter them.

            Returns \(defaultConnectionLimit) sockets to a page, in local port order, each with the \
            owning pid (pid), process_name (the executable's file name of that process), proc_fd, soi_kind, soi_family, soi_type, soi_protocol, insi_laddr, \
            insi_lport, insi_faddr, insi_fport, insi_vflag and, for TCP, tcpsi_state with its constant name in tcpsi_state_name. \(readingHelp)
            """,
        inputSchema: object(properties: [
            "state": choice(
                "'listening' (default): sockets waiting for traffic; 'established': TCP connections in use; 'all'.",
                socketStates, default: "listening"),
            "protocol": choice("Transport to list.", socketProtocols, default: "all"),
            "pid": integer("Only the sockets of this process id, from system_list_processes.", range: pidRange),
            "port": integer("Only sockets whose local or remote port is this.", range: portRange),
            "limit": limit("sockets", range: connectionLimitRange, default: defaultConnectionLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "socket")

    static let battery = Tool(
        name: batteryName,
        title: "Battery and power source",
        description: """
            Reads the power sources with IOPSCopyPowerSourcesInfo, IOPSGetPowerSourceDescription, \
            IOPSGetProvidingPowerSourceType, IOPSGetTimeRemainingEstimate and IOPMCopyBatteryInfo. \
            The hardware serial number and vendor data are withheld.

            Returns what the Mac runs on, the estimate of time remaining in seconds (-1 still \
            calculating, -2 unlimited power), every key the system publishes for each battery or UPS \
            under its kIOPS name (Current Capacity and Max Capacity, which are percent for Apple's own power \
            sources, Is Charging, Time to Empty, BatteryHealth, Temperature, Voltage and the rest) and the raw IOPMCopyBatteryInfo \
            dictionaries, which carry the cycle count where the Mac publishes it. A Mac with no \
            battery has an empty list. \(readingHelp)
            """,
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "power source")

    static let disks = Tool(
        name: disksName,
        title: "Disk counters",
        description: """
            Reads the Statistics dictionary of each IOBlockStorageDriver in the I/O registry. These \
            are whole-drive counters: the system offers no figure per process or per file. A drive is \
            named by the BSD Name of its whole-disk media, never by model or serial number.

            Returns \(defaultDiskLimit) drivers to a page, in name order, each with BSD Name, the \
            registry entry id and the Statistics keys as the driver publishes them (Bytes (Read), \
            Bytes (Write), Operations (Read), Operations (Write), Total Time (Read), Total Time \
            (Write), Latency Time, Retries, Errors and the rest), cumulative since the driver was \
            created; times are nanoseconds. \(readingHelp)
            """,
        inputSchema: object(properties: [
            "limit": limit("storage drivers", range: diskLimitRange, default: defaultDiskLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "storage driver")

    static let adapter = Tool(
        name: adapterName,
        title: "External power adapter",
        description: """
            Reads the attached AC power adapter with IOPSCopyExternalPowerAdapterDetails. The \
            adapter's serial number is withheld.

            Returns the adapter's kIOPSPowerAdapter keys (Watts, Current in mA, AdapterID, \
            AdapterRevision, FamilyCode, Source) as the system publishes them, or null when no \
            adapter is attached or the system returns none. \(readingHelp)
            """,
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "power adapter")

    static let assertions = Tool(
        name: assertionsName,
        title: "Power assertions by process",
        description: """
            Reads the power assertions that keep this Mac or its display awake with \
            IOPMCopyAssertionsByProcess and IOPMCopyAssertionsStatus. 'pid' keeps one process.

            Returns the system-wide level of each assertion type (IOPMCopyAssertionsStatus), then \
            \(defaultAssertionLimit) processes to a page in pid order, each with its pid, its process_name \
            (the executable's file name, or null when the process is gone) and its assertions as IOPMCopyAssertionsByProcess publishes them (AssertType, AssertLevel, \
            AssertName and the rest). \(readingHelp)
            """,
        inputSchema: object(properties: [
            "pid": integer("Only the assertions held by this process id, from system_list_processes.", range: pidRange),
            "limit": limit("processes", range: assertionLimitRange, default: defaultAssertionLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "process")

    static let events = Tool(
        name: eventsName,
        title: "Scheduled power events",
        description: """
            Lists the scheduled wake, power-on, sleep, shutdown and restart events with \
            IOPMCopyScheduledPowerEvents.

            Returns \(defaultEventLimit) events to a page in the order the system lists them, each \
            with the time, the app that scheduled it and the type, as the system publishes them. \
            An empty list means none is scheduled. \(readingHelp)
            """,
        inputSchema: object(properties: [
            "limit": limit("events", range: eventLimitRange, default: defaultEventLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "power event")

    static let thermal = Tool(
        name: thermalName,
        title: "Thermal state",
        description: """
            Reads the thermal state with ProcessInfo.thermalState, IOPMGetThermalWarningLevel and \
            IOPMCopyCPUPowerStatus.

            Returns the thermal state (nominal, fair, serious or critical), the raw thermal warning \
            level and the CPU power limits (CPU_Speed_Limit, CPU_Available_CPUs, \
            CPU_Scheduler_Limit) as the system publishes them. A value the system has not \
            published is null. \(readingHelp)
            """,
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "machine")
}
