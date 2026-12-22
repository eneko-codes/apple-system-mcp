import Foundation

extension ToolCatalog {

    public static let volumesName = "system_list_volumes"
    public static let disksName = "system_list_disk_io_statistics"
    public static let volumeLimitRange = 1...40
    public static let defaultVolumeLimit = 20
    public static let diskLimitRange = 1...30
    public static let defaultDiskLimit = 10

    static let volumes = SystemTool(
        Tool(
            name: volumesName,
            title: "Mounted volumes and free space",
            description: "Lists mounted volumes with their sizes and free space.",
            inputSchema: Schema.object(properties: [
                "include_hidden": Schema.boolean("Also list system-internal volumes.", default: false),
                "limit": Schema.limit("volumes", range: volumeLimitRange, default: defaultVolumeLimit),
                "offset": Schema.offset,
            ]),
            annotations: .readOnly, effect: .read, on: "volume")
    ) { try $0.volumes($1, $2) }

    static let disks = SystemTool(
        Tool(
            name: disksName,
            title: "Disk counters",
            description: "Reads the cumulative I/O counters of each storage drive.",
            inputSchema: Schema.object(properties: [
                "limit": Schema.limit("storage drivers", range: diskLimitRange, default: defaultDiskLimit),
                "offset": Schema.offset,
            ]),
            annotations: .readOnly, effect: .read, on: "storage driver")
    ) { try $0.disks($1, $2) }
}

extension SystemTools {

    private static let virtualFileSystems: Set<String> = ["devfs", "autofs", "nullfs", "devicefs"]

    static func isSystemVolume(_ volume: Record) -> Bool {
        if virtualFileSystems.contains(volume[Field.fileSystemType]?.stringValue ?? "") { return true }
        let mount = volume[Field.mountPoint]?.stringValue ?? ""
        return mount.hasPrefix("/System/Volumes/") && mount != "/System/Volumes/Data"
    }

    func volumes(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let includeHidden = try arguments.bool("include_hidden", default: false)
        let page = try arguments.page(
            defaultLimit: ToolCatalog.defaultVolumeLimit, limits: ToolCatalog.volumeLimitRange)
        let all = try source.volumes()
        let shown = (includeHidden ? all : all.filter { !Self.isSystemVolume($0) })
            .sorted {
                Self.namePrecedes(
                    $0[Field.mountPoint]?.stringValue ?? "", $1[Field.mountPoint]?.stringValue ?? "")
            }
        var notices = arguments.notices
        if all.count > shown.count {
            notices.append(
                Notice.notShown(
                    count: all.count - shown.count, things: "volumes", pass: "include_hidden=true"))
        }
        return paged(
            shown, page: page, things: "volumes", notices: notices,
            empty: includeHidden
                ? "macOS reported no mounted volume." : "No volume is mounted besides the system-internal ones.",
            object: { $0[Field.mountPoint]?.stringValue.map { TouchedObject(name: $0) } }
        ) {
            render(reading, ["volumes": .array($0.map(Value.object))])
        }
    }

    func disks(_ reading: Record, _ arguments: Arguments) throws -> SystemReply {
        let page = try arguments.page(
            defaultLimit: ToolCatalog.defaultDiskLimit, limits: ToolCatalog.diskLimitRange)
        let devices = try source.disks().sorted {
            let lhs = $0[Field.busName]?.stringValue ?? ""
            let rhs = $1[Field.busName]?.stringValue ?? ""
            return lhs == rhs
                ? ($0["IORegistryEntryGetRegistryEntryID"]?.intValue ?? 0)
                    < ($1["IORegistryEntryGetRegistryEntryID"]?.intValue ?? 0)
                : Self.namePrecedes(lhs, rhs)
        }
        return paged(
            devices, page: page, things: "storage drivers", notices: arguments.notices,
            empty: "macOS published no storage driver with I/O counters.",
            object: { $0[Field.busName]?.stringValue.map { TouchedObject(name: $0) } }
        ) {
            render(reading, ["drivers": .array($0.map(Value.object))])
        }
    }
}
