import Foundation

public enum SystemMCPServer {

    public static let name = "apple-system-mcp"
    public static let version = "1.0.0"

    /// Returned from `initialize`. It carries what per-tool descriptions cannot state
    /// once: that lists come in pages, that every percentage is a two-reading measurement,
    /// and what an ordinary process is and is not allowed to read.
    public static let instructions = """
        Reads the state of this Mac: processes, CPU, memory, network interfaces, mounted \
        volumes, open sockets, the battery and storage activity, through the system's own \
        interfaces (libproc, sysctl, Mach, getifaddrs, getfsstat, IOKit). No file contents, no \
        network connection, and nothing is ever changed, stopped or signalled.

        Start with system_get_overview for the machine as a whole, or system_list_processes for \
        what is using it. system_get_process inspects one pid, system_list_connections finds which \
        process owns a port, system_list_network and system_list_volumes cover traffic and disk space, \
        system_get_battery reports the power source and battery, and system_list_disks the read and \
        write activity of each drive.

        LISTS COME IN PAGES. system_list_processes, system_list_connections, system_list_network, \
        system_list_volumes and system_list_disks return one page of rows, and system_get_process lists \
        a process's children the same way. When rows exist that a result does not hold, its \
        first lines say how many there are and the offset of the next page: pass limit and \
        offset. A long argument listing in system_get_process is read one window at a time with \
        character_offset and max_characters. A size, a count or a wait outside its range is \
        moved to the nearest allowed value, and the first lines say which one was used; a \
        pid or a port outside its range is refused, and so is an argument a tool does not \
        take.

        TWO READINGS PER PERCENTAGE. CPU use, a process's CPU % and network and disk rates \
        are measured between two readings taken sample_ms apart. Each tool takes both itself, \
        so those calls take at least that long: by default \
        \(ToolCatalog.defaultSampleMilliseconds) ms for CPU, \
        \(ToolCatalog.defaultNetworkSampleMilliseconds) ms for network rates and \
        \(ToolCatalog.defaultDiskSampleMilliseconds) ms for disk rates, and at most \
        \(ToolCatalog.longestSampleMilliseconds) ms. A longer sample smooths bursts; sample_ms 0 \
        on system_list_network or system_list_disks returns totals only. CPU % is of ONE core: 100 is \
        one core busy, 400 is four.

        WHAT AN ORDINARY PROCESS MAY READ. This server runs as the person who started \
        it. macOS lets such a process list every process with its name, path, owner and \
        parent, but only read the CPU, memory, threads, disk, descriptors and sockets of \
        processes owned by the same user. Everything else shows n/a, and listings say how \
        many rows are affected. That is a property of the machine, not a fault, and not \
        something to work around. system_status reports the split.

        EVERY CALL IS BOUNDED. A call that has not finished after \
        \(SystemTools.defaultTimeout.components.seconds) seconds is abandoned and answered \
        with an error saying so; nothing is changed, because nothing is ever written. Retry \
        with a lower sample_ms or a narrower filter.

        pids are reused and go stale quickly: list again before using one seen a while ago.

        Command-line arguments are returned only by system_get_process with \
        include_arguments, because they can hold secrets. Values that look like secrets \
        are masked, best effort and never a guarantee, so treat that output as \
        sensitive. A process's environment is never read.

        Memory 'in use' is an approximation; the memory pressure level is the system's \
        own verdict and the better signal of trouble.

        This server never writes anything and has no way to stop, signal or reprioritise \
        a process.
        """

    /// The source is a parameter so the whole server can be driven by a double. Nothing in
    /// this function reads the machine by itself.
    public static func run(source: any SystemSource = DarwinSystemSource()) async {
        Diagnostics.started(version: version)
        await serveStandardStreams(handler: handler(tools: SystemTools(source: source)))
    }

    public static func handler(tools: SystemTools) -> MCPHandler {
        MCPHandler(
            name: name, version: version, instructions: instructions,
            catalog: ToolCatalog.all(), tools: tools)
    }
}
