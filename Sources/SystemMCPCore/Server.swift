import Foundation

public enum SystemMCPServer {

    public static let name = "apple-system-mcp"
    public static let version = "1.0.0"

    public static let instructions = """
        Reads the state of this Mac through the system's own interfaces: libproc, sysctl, Mach, getifaddrs, getfsstat, IOKit and ProcessInfo. Nothing is changed, stopped or signalled, and no file content or network connection is read.

        Every field keeps the name of the structure member, sysctl name or dictionary key it was read from, with the system's own value and unit. Nothing is computed: counters are cumulative and every result holds the time of its reading, so a rate is the difference of two readings.

        A process is shown with its name beside its pid. macOS lets this server read the counters, descriptors and sockets only of processes of the same user; the others are listed without them and the result says how many.

        Lists come in pages and a long argument listing in windows; each result says in its first lines what it left out and what to pass for the rest. A call that has not finished after \(SystemTools.defaultTimeout.components.seconds) seconds is abandoned.

        Command-line arguments are returned only by system_get_process with include_arguments, with values that look like secrets masked as well as can be done and never as a guarantee: treat them as sensitive. A process's environment is never read, and serial numbers are withheld.
        """

    public static func run(source: any SystemSource = DarwinSystemSource()) async {
        Diagnostics.started(version: version)
        await serveStandardStreams(
            handler: handler(tools: SystemTools(source: source), log: CallLog(server: name).append))
    }

    public static func handler(tools: SystemTools, log: @escaping @Sendable (String) -> Void) -> MCPHandler {
        MCPHandler(
            name: name, version: version, instructions: instructions,
            catalog: ToolCatalog.all(), tools: tools, log: log)
    }
}
