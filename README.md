<p align="center">
  <img src="extension/icon.png" width="128" height="128" alt="apple-system-mcp icon">
</p>

# apple-system-mcp

A local MCP server, written in Swift, that lets Claude read the state of this Mac:
processes, CPU, memory, network interfaces, mounted volumes, open sockets, the battery and
storage activity. It ships as a Claude extension.

It calls the system's own interfaces directly — libproc, sysctl, Mach, `getifaddrs`,
`getfsstat`, IOKit — with no helper programs, no shell, no network, no write of any kind
and no third-party code: the package has no dependencies, and the MCP protocol over stdio
is implemented here with Foundation. There is nothing to configure.

Not affiliated with or endorsed by Apple Inc. The icon is the one macOS ships for the
Activity Monitor app: it is Apple's artwork, used only to show what this server reads.

## Tools

| Tool | What it does |
|---|---|
| `system_status` | Checks that this server is running and how much of the machine it can read. It changes nothing. An ordinary process cannot read the processes owned by other users or by the system. |
| `system_get_overview` | Reads the state of the machine as a whole. CPU use is measured between two readings taken 'sample_ms' apart, so the call takes at least that long. Memory in use is an approximation built from app memory, wired and compressed pages, because the system documents no exact formula; pressure is the system's own verdict (normal, warning, critical). |
| `system_list_processes` | Lists the running processes; 'name_contains', 'user' and 'parent_pid' filter them. Every call takes a new sample, so the CPU order can shift between two pages. CPU % is measured between two readings 'sample_ms' apart and is a percentage of one core: 100 is one core fully busy, and a process using four cores can show 400. Memory is the physical footprint charged to the process. CPU, memory and threads are readable only for processes of the same user, because macOS withholds them from a process that is not root. A pid is reused and goes stale quickly. |
| `system_get_process` | Reads one process by its pid. CPU rate is measured over 'sample_ms' and is a percentage of one core. For a process of another user or of the system only the identity fields are readable. The process environment is never read. |
| `system_list_network` | Lists the network interfaces. Interfaces that are down, or have no address and no traffic, are listed only with 'include_inactive'. The counters are totals for the interface: the system offers no figure per process. |
| `system_list_volumes` | Lists the mounted volumes, without waiting on a network volume that has stopped answering. System-internal mounts (devfs, autofs, nullfs, devicefs and the helper volumes under /System/Volumes other than Data) are listed only with 'include_hidden'. |
| `system_list_connections` | Lists the open TCP and UDP sockets that are waiting for traffic: TCP in LISTEN, or UDP bound to a port with no peer. Connections in use are listed with 'state' set to 'established' or 'all', and UDP sockets that were never bound only with 'all'. 'pid', 'port' (local or remote) and 'protocol' filter them. Sockets are visible only for processes of the same user, so a service run by root or by another user is not listed. |
| `system_get_battery` | Reads what the Mac is running on (mains, battery or a UPS) and the state of each battery or UPS. The serial number is never read, and the cycle count is not available through the system's documented power-source interface. |
| `system_list_disks` | Reads the read and write activity of each storage driver (the internal drive, an external disk, a mounted disk image). These are whole-drive counters: the system offers no figure per process or per file. A drive is named by its BSD name (disk0), never by model or serial number. |

## Install

### Requirements

- macOS 26 or later, Apple silicon
- Swift 6.0 or later
- A code signing identity is optional. Ad-hoc signing works; see Signing.

### Build and install

Releases on GitHub carry the source only, with no package, so you build the package yourself. With Xcode or its command line tools installed, run `./scripts/pack.sh` from the repository folder. It builds the release binary for Apple silicon, signs it and writes `dist/apple-system-mcp.mcpb`. Then open `dist/apple-system-mcp.mcpb` with Claude Desktop: double-click it, or choose Settings › Extensions › Advanced settings › Install Extension.

### Signing

The Swift build leaves a signature made by the linker. macOS treats a binary signed that way as signed by nobody and never shows it a permission dialog, so the packaging script always signs the binary again.

Unless told otherwise, it signs ad hoc: a signature with no certificate behind it. That is enough for macOS to run the server. An ad-hoc signature carries no designated requirement, so the binary's identity changes with every rebuild; this server reads nothing macOS guards behind a permission, so no grant is lost when it does.

To give the binary an identity that survives rebuilds, sign with a certificate of your own: set `MCPB_SIGN_IDENTITY` to its name or its hash before running the script.

## Known limits

- **Other users' and the system's processes are visible but not readable.** Their CPU,
  memory, threads, descriptors and sockets show `n/a`. Sockets owned by a service that runs
  as root or as another user do not appear in `system_list_connections`.
- **No CPU frequency and no thermal state.** `hw.cpufrequency` is empty on Apple silicon and
  there is no sysctl for the thermal state. Only the battery's own temperature is reported.
- **No per-process network traffic and no GPU or energy figures.**
- **A pid is a moment in time.** Pids are reused, and a process that exits between two
  readings has no rate. Use a pid right after listing it.
- **Rates are averages over the sample.** A burst shorter than `sample_ms` is smoothed.
- **Each page is a new reading.** A call reads the machine again, so a row can move between
  two pages, above all when processes are ordered by CPU. Order by pid or name to see each
  process exactly once.

## Development

```bash
swift build
swift test
```

The suite runs against an in-memory double of the machine. A small suite, described in
`CLAUDE.md`, reads the test process itself and machine-wide totals to catch the faults a
double cannot: a wrong unit, a mis-decoded struct, a miscounted buffer. Manual checks
against a real process table are the owner's call; see `CLAUDE.md`.

## Licence

MIT.
