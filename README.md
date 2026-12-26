# apple-system-mcp

A local MCP server, written in Swift, that lets Claude read the state of this Mac: processes, code signatures, CPU, memory, network interfaces, DNS, router and proxies, mounted volumes, open sockets, the battery, the power adapter, power assertions, scheduled power events, the thermal state and storage activity. It ships as a Claude extension.

It calls the system's own interfaces directly (libproc, sysctl, Mach, `getifaddrs`, `getfsstat`, IOKit, SystemConfiguration, Security and `ProcessInfo`) with no helper programs, no shell, no network, no write of any kind and no third-party code: the package has no dependencies, and the MCP protocol over stdio is implemented here with Foundation. There is nothing to configure.

Not affiliated with or endorsed by Apple Inc.

## What a result looks like

Every field carries the name of the C structure member, sysctl name or dictionary key it was read from (`pbsi_comm`, `pti_resident_size`, `ri_phys_footprint`, `free_count`, `ifi_ibytes`, `f_bavail`, `Current Capacity`, `AssertType`), with the system's own value and unit. The server computes nothing: no percentage, no rate, no "memory in use".

A result explains its own fields. `units` groups the fields it holds by unit (bytes, Mach ticks, nanojoules, blocks of `f_bsize` bytes), and `meanings` puts words to the codes and flags it holds, such as protocol 6 for TCP. Both name only fields present in that result; a field whose unit no Apple source states is left out of `units`.

What a result lacks is said before the data: rows left out, fields macOS withholds and whose process it is, and, for an empty listing, what was searched. A reading that fails inside a larger result shows `not readable` or `not published by this Mac` in its place. A `pid` or `parent_pid` that names no process is an error.

A process is never shown by its pid alone: `process_name` (the executable's file name, or `pbsi_comm` when the path is unreadable) stands beside every pid, and `parent_process_name` beside the parent's.

Every result holds `timestamp`, `mach_continuous_time` and `mach_timebase_info`. Counters are cumulative, so a rate is two readings compared: call a tool twice, subtract the counters and divide by the difference of the two `mach_continuous_time` values converted with `mach_timebase_info` (nanoseconds = ticks × `numer` / `denom`). CPU times in libproc (`pti_total_user`, `ri_user_time`) are Mach ticks; the per-core ticks of `system_get_overview` are 32-bit counters that wrap, each core on its own.

## Tools

| Tool | What it reads |
|---|---|
| `system_status` | That the server runs and how many processes it can see and read. |
| `system_get_overview` | sysctl, `host_processor_info`, `host_statistics64`, `host_page_size` and `getloadavg`: Mac model (`hw.product`, `hw.target`), version, boot time, chip, per-core ticks, every `vm_statistics64` field, swap, memory pressure level, load. |
| `system_list_processes` | `proc_listallpids`, `PROC_PIDT_SHORTBSDINFO`, `PROC_PIDTASKINFO`, `proc_pid_rusage`: the `pbsi_*` fields, path, process and parent names, owner name and the raw `pti_*` and `ri_*` counters. Filters `name_contains`, `user`, `parent_pid`; sort by `cpu_time`, `memory`, `name` or `pid`. |
| `system_get_process` | One pid: every `pbi_*`, `pti_*` and `ri_*` field, whether the program runs Intel or Apple silicon code (`PROC_PIDARCHINFO`), working directory, descriptor count and named child pids. |
| `system_get_process_arguments` | One pid: the command line (`KERN_PROCARGS2`) with likely secrets masked. |
| `system_get_process_signature` | One pid: `SecCodeCopySigningInformation` (signing identifier, team and flags) and `SecCodeCheckValidity`, alone and with the requirements `anchor apple` and `anchor apple generic`. |
| `system_list_network` | `NET_RT_IFLIST2` (`if_msghdr2`), `IFMIB_IFDATA` (the 64-bit `if_data64`) and `getifaddrs`. Down or idle interfaces only with `include_inactive`. |
| `system_get_network_configuration` | `SCDynamicStoreCopyMultiple` (primary interface, router and DNS servers in use, and the DNS servers a service such as a VPN has for its own domains) and `SCDynamicStoreCopyProxies`. |
| `system_list_volumes` | `getfsstat` with `MNT_NOWAIT`: every `statfs` field. Volumes that macOS hides from browsing (`MNT_DONTBROWSE`), other than the data volume, only with `include_hidden`. |
| `system_list_connections` | `PROC_PIDLISTFDS` and `PROC_PIDFDSOCKETINFO`: sockets with the owning pid and its name. Filters `state`, `protocol`, `pid`, `port`. |
| `system_get_battery` | `IOPSGetPowerSourceDescription` (every key), `IOPSGetProvidingPowerSourceType`, `IOPSGetTimeRemainingEstimate` and `IOPMCopyBatteryInfo` (which carries the cycle count where the Mac publishes it). |
| `system_get_power_adapter` | `IOPSCopyExternalPowerAdapterDetails`: watts, current, source. |
| `system_list_power_assertions` | `IOPMCopyAssertionsByProcess` and `IOPMCopyAssertionsStatus`, each process with its name; filter `pid`. |
| `system_list_scheduled_power_events` | `IOPMCopyScheduledPowerEvents`: time, app and type of each event, with the name of the process that scheduled it. |
| `system_get_thermal_state` | `ProcessInfo.thermalState`, `ProcessInfo.isLowPowerModeEnabled`, `IOPMGetThermalWarningLevel` and `IOPMCopyCPUPowerStatus`. |
| `system_list_disk_io_statistics` | The `Statistics` dictionary of each `IOBlockStorageDriver`, named by its BSD Name. |

Every tool only reads, and each is its own permission switch in Claude. Listings come in pages (`limit`, `offset`) and say before the data how much they left out. Serial numbers of batteries and of the power adapter are withheld: any key whose name contains "serial" is left out of those readings.

`system_get_network_configuration` withholds proxy user names, proxy auto-configuration scripts, all but the scheme, host and port of a proxy configuration address, and any other proxy text with a character that a host pattern does not have, such as `@` or `?`, and says when it did.

## Code signatures

`system_get_process_signature` checks that the running program matches a valid signature, and whether Apple signed it (`anchor apple`) or a certificate that Apple issued did (`anchor apple generic`). A signer can write any identifier and team. The team is confirmed when the certificate names it or the App Store signed the program; the identifier stays the signer's choice. The result says when no Apple-issued certificate backs the signature, when the certificate does not confirm the team, and when the file on disk is no longer the program that is running. Whether the certificate was revoked is not checked, because that needs the network. The certificates, which carry legal names, are not returned.

It is a tool of its own because it is the only one that opens a file. It checks the signature with `kSecCSNoNetworkAccess` first, since `SecCodeCopySigningInformation` alone validates the certificate chain and may let macOS go online.

## Command-line arguments

`system_get_process_arguments` returns the arguments of one process of your own user, and a command line often holds secrets. It is a tool of its own so that it can be switched off alone. The masking is best effort and never a guarantee: it replaces with `<redacted>`

- the value of a flag or variable whose name holds a secret word (`token`, `secret`, `password`, `passwd`, `passphrase`, `key`, `pass`, `pwd`, `auth`, `cookie` and similar), as `--password x`, `--password=x`, `API_KEY=x` or `-Dpassword=x`;
- Authorization, cookie and API-key headers, as `-H "Authorization: Bearer …"` or `--header=…`;
- the password of `-u user:password` and `--user`, and the password attached to `-p` for the MySQL clients;
- passwords in URLs and in query strings and fragments;
- secrets in JSON and in assignments inside an argument, such as `{"apiKey":"…"}` or `token = '…'` in code passed to `-c`;
- well-known token formats: GitHub, GitLab, OpenAI-style `sk-`, Stripe, Slack, Hugging Face, npm, PyPI, AWS access key ids, Google API keys and OAuth tokens, and JSON Web Tokens.

A secret in any other form, such as a bare password in a position no flag names, a value that starts like an option, or an unusual format, is returned as it is. The environment of a process is never read. The arguments are never written to the log.

## What it can reach

It reads the machine and needs no permission from macOS. One tool can make a dialog appear: `system_get_process_signature` opens the program's file, so macOS may ask for access when that file is in a folder it protects, such as Documents or an external drive. macOS lets an ordinary process list every process with its name, path, owner and parent, but read the CPU, memory, descriptors and sockets only of processes owned by the same user; for the others the `pti_*` and `ri_*` fields are absent, the result says which process or how many rows are affected, and `system_status` reports the split. It writes only its own log.

## Why it is outside the App Sandbox

It runs as the person who started it, with no entitlements, because the App Sandbox stops it listing processes. Measured on macOS 27.3 with only `com.apple.security.app-sandbox` set: `proc_listallpids` fails with error 1 (so `system_list_processes` and `system_list_connections` have nothing to list), `proc_pid_rusage` and the descriptor list of other processes fail, and `proc_listchildpids` finds no children. The tools that read sysctl, Mach statistics, `getifaddrs`, `getfsstat` and IOKit work inside the sandbox. A rule in `com.apple.security.temporary-exception.sbpl` restores the process calls, but that key is documented nowhere in Apple's entitlement reference, so this server does not rely on it. Nothing in the code writes a file other than the log, signals a process or opens a connection.

## Log

Every call is logged, reads included, to `~/Library/Logs/codes.eneko.mcp/apple-system-mcp-<date>.jsonl`, one JSON object a line, readable by your account only and kept for 90 days. A line holds the time, the tool, its effect, the kind of object, the name and pid of each process or the name of each interface, volume or drive touched (a name is cut to 60 characters), how many there were, the outcome, the kind of error and the duration. It never holds an argument, a result or the command line of a process.

## Install and build

Requirements: macOS 27.0 or later on Apple silicon, and Swift 6.0 or later (Xcode 27 ships it).

Run `./scripts/pack.sh` from the repository folder. It builds the release binary for Apple silicon, takes the icon from the Activity Monitor installed on this Mac (the icon is never committed), signs the binary, checks the tools and writes `dist/apple-system-mcp.mcpb`. Set `MCPB_SIGN_IDENTITY` to the name or hash of a signing certificate; unset, it signs ad hoc. Then open `dist/apple-system-mcp.mcpb` with Claude Desktop.

```bash
swift build --build-tests
swift test
```

The tests run against an in-memory double of the machine. A small suite reads only the test process itself, machine-wide totals, the thermal state and the interfaces' byte counters, to catch a wrong name, a mis-decoded structure or a miscounted buffer that a double cannot.

## Known limits

- **What was run.** The tests, which use invented processes, paths and addresses, and the packed binary over standard input: `initialize`, `tools/list` and a call with a wrong argument. Every tool was also called at least once on a real Apple silicon Mac, on macOS 27.3, where the signature of a program whose file was replaced while it ran was announced as not matching. No proxy with credentials was read there: their removal is tested with invented addresses. That Mac publishes no `IOPMCopyBatteryInfo` (and so no cycle count), thermal warning level or CPU power limits, so those are decoded from the documented interfaces only.
- **Other users' and the system's processes are visible but not readable.** Their `pti_*` and `ri_*` fields are absent, and their sockets do not appear in `system_list_connections`.
- **The masking of arguments is best effort**, as described above.
- **No CPU frequency.** `hw.cpufrequency` is empty on Apple silicon.
- **No per-process network traffic and no GPU figures.**
- **Energy is per process only.** `system_get_process` passes through the kernel's own counters (`ri_energy_nj`, `ri_billed_energy` and similar, in nanojoules). There is no figure for the whole machine.
- **No Intel process was read.** The processor type of a program running through Rosetta follows Apple's published kernel source, which records the type the file was built for.
- **A pid is a moment in time.** Pids are reused. Use a pid right after listing it.
- **Rates are yours to take**, from two readings.
- **Each page is a new reading**, so a row can move between two pages when processes are ordered by CPU time. Order by pid or name to see each process exactly once.
- **A process holding very many power assertions** is one row of `system_list_power_assertions` and cannot be split. The name an app gives an assertion is passed through as the system publishes it.
- **Not offered:** thread lists, open-file paths, memory regions, the process environment, sensors, GPU figures, and anything that stops or changes a process.

## Licence

MIT.
