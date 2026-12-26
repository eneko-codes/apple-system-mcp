# CLAUDE.md

## Data rule

The server only reads. Everything it reads is live state of the machine it runs on: which programs are running, who owns them, what they have open, where they listen, how they are invoked, who signed them, and which network configuration is in use.

Tests run against fakes: `FakeSystemSource`, an in-memory machine with invented processes, paths and addresses. Never the owner's real process table.

`DarwinSelfTests` is the one narrow exception, because a fake cannot catch a wrong name, a mis-decoded structure or a miscounted buffer. It reads only the test process itself (its own counters, identity, signature, arguments, name and the sockets it opens), machine-wide totals that carry no names, paths or contents, the thermal state, and the network interfaces, to check their byte counters. It must never list another process, read another process's sockets or arguments, or read a volume's name.

Debugging against live data is the owner's call, never yours: ask once, as an explicit choice, saying exactly what you will run, which live data it touches and what it creates. `system_list_processes` names and shows the owner of every running program, `system_list_connections` names the programs listening on ports, `system_get_process_arguments` returns command lines. The battery, the power adapter, the assertions, the scheduled events and the storage drivers and the network configuration are not read by any test.

The data lives in the kernel, not in files, so `$TMPDIR` is no fixture: a double is the only one.

## What this is

A local MCP server (Swift 6, stdio) that reads the state of a Mac through libproc, sysctl, Mach, `getifaddrs`, `getfsstat`, IOKit, SystemConfiguration, Security and `ProcessInfo`. No Apple events, no helper programs, no shell, no network, no write except the call log, no user configuration and no third-party dependency: the MCP protocol is `MCPServer.swift` over Foundation.

## Not sandboxed, deliberately

The App Sandbox stops `proc_listallpids` (error 1), and with it every list of processes and sockets, and the descriptors and resource usage of other processes. The tools over sysctl, Mach, `getifaddrs`, `getfsstat` and IOKit work inside it. A `temporary-exception.sbpl` rule restores the process calls but is documented nowhere in Apple's entitlement reference, so it is not used. There is no entitlements file and no `check-sandbox.sh`; `VersionTests` holds that, and the README states the measured reason.

## System interfaces

Apple publishes no online reference for libproc or the Mach host calls; their contract is the public SDK header (`$(xcrun --show-sdk-path)/usr/include`). IOKit's power interfaces are documented in `IOPowerSources.h`, `IOPSKeys.h`, `IOPMLib.h` and `IOPM.h` under `IOKit.framework/Headers`. The configuration store is documented in `SCDynamicStore*.h` and `SCSchemaDefinitions.h`, code signatures in `SecCode.h`, `SecStaticCode.h` and `CSCommon.h`; what those headers leave open is in Apple's published `Security` source. The BSD calls have manual pages, archived [here](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/).

## Native surface used

`proc_listallpids`, `proc_pidinfo` (`PROC_PIDT_SHORTBSDINFO`, `PROC_PIDTBSDINFO`, `PROC_PIDTASKINFO`, `PROC_PIDVNODEPATHINFO`, `PROC_PIDARCHINFO`, `PROC_PIDLISTFDS`), `proc_pidfdinfo` (`PROC_PIDFDSOCKETINFO`), `proc_pidpath`, `proc_pid_rusage` (`RUSAGE_INFO_V6`), `proc_listchildpids`, `KERN_PROCARGS2`; sysctl (`kern.*`, `hw.*`, `vm.swapusage`, `kern.memorystatus_vm_pressure_level`, `NET_RT_IFLIST2`, `IFMIB_IFDATA`); `host_processor_info`, `host_statistics64`, `host_page_size`, `getloadavg`; `getifaddrs`, `getfsstat`; `IOPSCopyPowerSourcesInfo` and its siblings, `IOPSCopyExternalPowerAdapterDetails`, `IOPMCopyBatteryInfo`, `IOPMCopyAssertionsByProcess`, `IOPMCopyAssertionsStatus`, `IOPMCopyScheduledPowerEvents`, `IOPMGetThermalWarningLevel`, `IOPMCopyCPUPowerStatus`; `IOBlockStorageDriver` statistics from the I/O registry; `SCDynamicStoreCopyMultiple`, `SCDynamicStoreCopyProxies`; `SecCodeCopyGuestWithAttributes`, `SecCodeCopyStaticCode`, `SecCodeCheckValidity`, `SecRequirementCreateWithString`, `SecCodeCopySigningInformation`; `ProcessInfo.thermalState` and `isLowPowerModeEnabled`.

## Native surface not used

Grounded in the SDK headers and in `sysctl` run on this machine, not in recollection.

- **`task_for_pid` / `task_info` on other processes.** Except for the caller's own process they are expected to need root or debugging entitlements, and libproc returns the same figures without them.
- **Anything that stops or changes a process**: `kill`, `setpriority`, and the `proc_terminate*`, `proc_signal_*`, `proc_set_dirty`/`proc_clear_dirty`/`proc_track_dirty`, `proc_setpcontrol`, `proc_set_no_smt`, `proc_set_csm` family declared in `libproc.h`. `IOPMSchedulePowerEvent` and `IOPMCancelScheduledPowerEvent` write.
- **The process environment.** `KERN_PROCARGS2` returns it after the arguments; `ProcessArguments.parse` stops at `argc` and never decodes it, because that is where tokens usually live.
- **Open-file paths** (`PROC_PIDFDVNODEPATHINFO`) and **thread lists** (`PROC_PIDLISTTHREADS`): readable, held back until the owner decides, because open paths are private. **Memory regions** (`PROC_PIDREGIONINFO`) are not read. Only the descriptor count is reported.
- **Per-process network traffic.** No public function offers it; the only source found is a command-line tool, not a C interface.
- **CPU frequency.** `hw.cpufrequency` is empty on Apple silicon.
- **The battery's registry entry** (`AppleSmartBattery`). The cycle count comes from `IOPMCopyBatteryInfo` (`kIOBatteryCycleCountKey`), which `IOPMLib.h` documents as supported but not recommended; it is passed through raw when the Mac publishes it.
- **Sensors, GPU figures and machine-wide energy.** The per-process energy counters of `rusage_info_v6` are passed through.
- **Certificates and entitlements in a signature.** `SecCodeCopySigningInformation` returns them; `DarwinSystemSource.signatureKeys` keeps the identifier, team and flags only, because certificates carry legal names. The platform identifier is left out because anybody can sign with one.
- **`hw.model` and `hw.machine`**: deprecated in `sys/sysctl.h` for `hw.target` and `hw.product`.
- **Proxy credentials.** The `*User` keys, the auto-configuration script and all but the scheme, host and port of its address are removed in `NetworkConfigurationTools.swift`, at every depth, because the proxies of one interface are nested under a key no header names.
- **Serial numbers.** `kIOPSHardwareSerialNumberKey`, `kIOPSPowerAdapterSerialNumberKey`, `kIOPSVendorDataKey` and `kIOPMPSSerialKey`, and any other key whose name contains "serial", are withheld from every power pass-through (`DarwinSystemSource.isWithheld`). The word rule exists because the adapter on a real Mac published its serial number as `SerialString`, a name no header gives. A drive's model, serial number and SMART data are not read; a drive is named by the BSD name of its whole-disk `IOMedia`.
- **Interface counters from `getifaddrs` or `NET_RT_IFLIST2`.** macOS gives a process without its private statistics entitlement byte counts cut to 32 bits and rounded to 1,024 there. They come from `IFMIB_IFDATA`, which gives them whole; `DarwinSelfTests` holds that.
- **`host_statistics` with `HOST_VM_INFO`** (32-bit counters); `host_statistics64` is used.
- **`statfs64`, `fstatfs64`, `getfsstat64`, `getmntinfo64`**: deprecated since macOS 10.6 in `sys/mount.h`.
- **`MNT_WAIT` on `getfsstat`**: it can hang on a network volume that has stopped answering; `MNT_NOWAIT` is used.

## Facts easy to get wrong

- **libproc CPU times are Mach ticks**, not nanoseconds (`pti_total_user`, `ri_user_time`). They are returned raw, and every result carries `mach_timebase_info` to convert them; `DarwinSelfTests` checks the conversion on the test process.
- **`proc_listallpids` and `proc_listchildpids` return a count of pids**, while the buffer size argument is in bytes.
- **Per-core scheduler ticks are 32 bits and wrap**, each core on its own. They are returned raw.
- **A socket port is stored in network byte order in the low 16 bits of an `int`.**
- **Battery capacity is percent for Apple's own power sources**, per `IOPSKeys.h`; another source may use mAh. A time of -1 means the system is still working it out.
- **Disk counters are per driver and since it was created.** `Total Time` is nanoseconds. The `Statistics` dictionary is passed through with the driver's own keys.
- **Without root, only same-user processes answer** `PROC_PIDTBSDINFO`, `PROC_PIDTASKINFO`, `proc_pid_rusage`, `PROC_PIDLISTFDS` and `KERN_PROCARGS2`. `PROC_PIDT_SHORTBSDINFO` and `proc_pidpath` answer for every process. For the rest the `pti_*` and `ri_*` fields are absent, and a notice names the process and its owner, or says how many rows are affected.
- **`proc_listchildpids` returns 0 on failure as well as for no children**; `errno`, cleared first, tells them apart.
- **A key can mean two things.** `Current` is milliamps in `IOPSGetPowerSourceDescription` and the charge in `IOPMCopyBatteryInfo`; `FieldGuide` qualifies such a key with the top-level field that holds it.
- **A 64-bit value that does not fit `Int`** becomes decimal text in the result, never a wrapped number.

- **`SecCodeCopySigningInformation` validates the certificate chain on its own and may go online.** `SecCodeCheckValidity` with `kSecCSNoNetworkAccess` comes first on the same code: it stores the flag and the outcome, and the later call reuses both.
- **A signature read from disk may not be the running program's.** `SecCodeCheckValidity` on the running code compares the two; `SecStaticCodeCheckValidity` does not.
- **The global DNS entry is not all of DNS.** A VPN that answers only for its own domains appears in its service's entry, with `SupplementalMatchDomains`.

## Architecture

`SystemSource` is the only door to the machine. `DarwinSystemSource` implements it over the C interfaces and returns `Record`s (`[String: Value]`) whose keys are the system's own names. C structures are converted by `NativeFields.record(of:)`, which reflects over the imported structure, so a member is named exactly as the header names it and nothing is listed by hand; a member whose name contains `reserved` or `rfu` is skipped. Property-list values are converted by `NativeFields.value(coreFoundation:)`. `Field` holds the few keys the tools filter and sort on.

A tool is one `SystemTool`: its definition and its function, declared together in the file of its area (`ProcessTools`, `NetworkTools`, `NetworkConfigurationTools`, `StorageTools`, `PowerTools`, `MachineTools`, `ServerTools`) and listed once in `ToolCatalog.tools`.

`SystemTools.render` adds `units` and `meanings` to every result from `FieldGuide`. A unit or a code goes there only from an SDK header or Apple's published kernel source; a field without one is left out. A reading that may fail inside a larger result goes through `Value.orFailure`, never `try?`. `SystemTools.paged` requires the sentence that explains an empty listing.

No rate, percentage or sum is computed: `DarwinSystemSource.reading()` stamps each result with `timestamp`, `mach_continuous_time` and `mach_timebase_info`, and the caller compares two readings. Own logic is limited to validating arguments, paging, the filters, the names beside pids and masking secrets in command-line arguments.

A process is named beside every pid it appears with: `process_name` is the last component of `proc_pidpath`, or `pbsi_comm` when the path is unreadable. Where a tool has a pid it adds `process_name`, and `parent_process_name` beside a parent pid.

`ProcessArguments.redact` is a masking of secrets and never a guarantee. A form that leaks is added to `ProcessRedactionTests` first, with invented values, and the masking is corrected until that test passes.

Sizes are constants in `ToolCatalog`, and the schemas quote them by interpolation. `Arguments.int` moves a quantity into its range and collects the notice; `Arguments.optionalIdentifier` refuses a pid or a port outside its range. A listing sorts into a stated order and goes through `ToolStandard.page`; `BoundsTests` holds every bound, notice and length, and a new listing gets an entry in its `listings`.

Each tool function returns a `SystemReply`: its text with the objects it touched (a process by name and pid, an interface, a volume, a drive).

## Changes

- Three files carry the version and must agree: `extension/manifest.json`, `SystemMCPServer.version` and `CFBundleShortVersionString` in `Resources/Info.plist`. `VersionTests` checks it.
- The text the model reads is code: the tool and argument descriptions and the manifest `tools` and `long_description` change in the same commit as the behaviour. A shipped string never names another server; `CatalogueTests` greps for `-mcp`.
- The server is Apple silicon only. `scripts/pack.sh` builds for arm64 alone and fails on any other architecture.
