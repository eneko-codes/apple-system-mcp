import Foundation

public typealias Record = [String: Value]

public enum Field {
    public static let pid = "pbsi_pid"
    public static let parentPID = "pbsi_ppid"
    public static let userID = "pbsi_uid"
    public static let shortName = "pbsi_comm"
    public static let executablePath = "proc_pidpath"
    public static let userName = "getpwuid_r"
    public static let totalUser = "pti_total_user"
    public static let totalSystem = "pti_total_system"
    public static let footprint = "ri_phys_footprint"
    public static let socketOwner = "pid"
    public static let socketProtocol = "soi_protocol"
    public static let localPort = "insi_lport"
    public static let remotePort = "insi_fport"
    public static let tcpState = "tcpsi_state"
    public static let interfaceName = "if_indextoname"
    public static let interfaceFlags = "ifm_flags"
    public static let interfaceAddresses = "getifaddrs"
    public static let interfaceData = "ifmd_data"
    public static let inputBytes = "ifi_ibytes"
    public static let outputBytes = "ifi_obytes"
    public static let mountPoint = "f_mntonname"
    public static let mountFlags = "f_flags"
    public static let busName = "BSD Name"
    public static let processName = "process_name"
    public static let schedulingProcess = "appPID"
    public static let serviceName = "service_name"
    public static let parentProcessName = "parent_process_name"
}

public struct SystemReply: Sendable {
    public var text: String
    public var objects: [TouchedObject]
    public var count: Int?

    public init(_ text: String, objects: [TouchedObject], count: Int? = nil) {
        self.text = text
        self.objects = objects
        self.count = count
    }
}
