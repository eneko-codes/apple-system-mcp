import Foundation
import Testing

@testable import SystemMCPCore

@Suite("Bounds")
struct BoundsTests {
    struct Listing: Sendable, CustomTestStringConvertible {
        var tool: String
        var rowsKey: String
        var limits: ClosedRange<Int>
        var defaultLimit: Int
        var arguments: [String: Value] = [:]
        var things: String
        var source: @Sendable (Int) -> FakeSystemSource
        var testDescription: String { tool }

        func call(_ count: Int, _ extra: [String: Value] = [:]) async -> ToolResult {
            await SystemMCPCoreTests.call(tool, arguments.merging(extra) { _, new in new }, source: source(count))
        }

        func rows(_ result: ToolResult) -> Int { result.json[rowsKey]?.arrayValue?.count ?? 0 }
    }

    private static func wide(_ prefix: String, _ fields: Int) -> Record {
        Dictionary(uniqueKeysWithValues: (0..<fields).map { ("\(prefix)_\($0)", Value.int(1_234_567_890_123 + $0)) })
    }

    private static let longPath = "/Applications/" + String(repeating: "x", count: 150) + ".app/Contents/MacOS/tool"

    private static let processes = Listing(
        tool: ToolCatalog.processesName, rowsKey: "processes", limits: ToolCatalog.processLimitRange,
        defaultLimit: ToolCatalog.defaultProcessLimit, arguments: ["sort_by": "pid"], things: "processes",
        source: { count in
            FakeSystemSource {
                $0.processes = (0..<count).map { index in
                    var row = Sample.process(pid: index + 1, name: "p\(index)")
                    row[Field.executablePath] = .string(longPath)
                    row[Field.userName] = .string("a-user-name")
                    row.merge(wide("pbsi_extra", 4)) { current, _ in current }
                    return row
                }
            }
        })

    private static let connections = Listing(
        tool: ToolCatalog.connectionsName, rowsKey: "sockets", limits: ToolCatalog.connectionLimitRange,
        defaultLimit: ToolCatalog.defaultConnectionLimit, things: "sockets",
        source: { count in
            FakeSystemSource {
                $0.processes = [Sample.process(pid: 10, name: "alpha")]
                $0.sockets = (0..<count).map { index in
                    var row = Sample.socket(pid: 10, port: 10_000 + index)
                    row["insi_laddr"] = .string("2001:db8:85a3:8d3:1319:8a2e:370:7348")
                    row.merge(wide("soi", 12)) { current, _ in current }
                    return row
                }
            }
        })

    private static let network = Listing(
        tool: ToolCatalog.networkName, rowsKey: "interfaces", limits: ToolCatalog.interfaceLimitRange,
        defaultLimit: ToolCatalog.defaultInterfaceLimit, things: "interfaces",
        source: { count in
            FakeSystemSource {
                $0.interfaces = (0..<count).map { index in
                    var row = Sample.interface("en\(index)", addresses: [
                        "192.0.2.1", "2001:db8:85a3:8d3:1319:8a2e:370:7348", "fe80::1111:2222:3333:4444%en\(index)",
                    ])
                    row.merge(wide("ifm", 8)) { current, _ in current }
                    var data = row[Field.interfaceData]?.objectValue ?? [:]
                    data.merge(wide("ifi", 26)) { current, _ in current }
                    row[Field.interfaceData] = .object(data)
                    return row
                }
            }
        })

    private static let volumes = Listing(
        tool: ToolCatalog.volumesName, rowsKey: "volumes", limits: ToolCatalog.volumeLimitRange,
        defaultLimit: ToolCatalog.defaultVolumeLimit, things: "volumes",
        source: { count in
            FakeSystemSource {
                $0.volumes = (0..<count).map { index in
                    var row = Sample.volume("/Volumes/" + String(repeating: "v", count: 60) + "\(index)")
                    row.merge(wide("f", 14)) { current, _ in current }
                    row["f_mntfromname"] = .string("/dev/" + String(repeating: "d", count: 80))
                    return row
                }
            }
        })

    private static let disks = Listing(
        tool: ToolCatalog.disksName, rowsKey: "drivers", limits: ToolCatalog.diskLimitRange,
        defaultLimit: ToolCatalog.defaultDiskLimit, things: "storage drivers",
        source: { count in
            FakeSystemSource {
                $0.disks = (0..<count).map { index in
                    [
                        Field.busName: .string("disk\(index)"),
                        "IORegistryEntryGetRegistryEntryID": .int(index),
                        "Statistics": .object(wide("Statistic key with spaces", 16)),
                    ]
                }
            }
        })

    private static let assertions = Listing(
        tool: ToolCatalog.assertionsName, rowsKey: "IOPMCopyAssertionsByProcess",
        limits: ToolCatalog.assertionLimitRange, defaultLimit: ToolCatalog.defaultAssertionLimit,
        things: "processes",
        source: { count in
            FakeSystemSource {
                $0.assertionsByProcess = Dictionary(
                    uniqueKeysWithValues: (0..<count).map { index in
                        (
                            Int32(index + 1),
                            (0..<2).map { _ in
                                Value.object(wide("AssertionKey", 10).merging([
                                    "AssertName": .string(String(repeating: "n", count: 120))
                                ]) { current, _ in current })
                            }
                        )
                    })
            }
        })

    private static let events = Listing(
        tool: ToolCatalog.eventsName, rowsKey: "IOPMCopyScheduledPowerEvents",
        limits: ToolCatalog.eventLimitRange, defaultLimit: ToolCatalog.defaultEventLimit,
        things: "events",
        source: { count in
            FakeSystemSource {
                $0.events = (0..<count).map { _ in
                    .object([
                        "time": .string("2026-01-02T03:04:05+00:00"),
                        "scheduledby": .string(String(repeating: "b", count: 80)), "eventtype": "wake",
                    ])
                }
            }
        })

    private static let listings = [processes, connections, network, volumes, disks, assertions, events]

    @Test("A page at the default size fits about one usual page; one at the maximum fits a result", arguments: listings)
    func pageSizes(_ listing: Listing) async {
        let usual = await listing.call(listing.limits.upperBound + 5)
        #expect(listing.rows(usual) == listing.defaultLimit)
        #expect(usual.text.utf16.count <= ToolStandard.usualPage + ToolStandard.usualPage / 2, "\(listing.tool) default page is \(usual.text.utf16.count)")

        let largest = await listing.call(
            listing.limits.upperBound + 5, ["limit": .int(listing.limits.upperBound)])
        #expect(largest.text.utf16.count <= ToolStandard.longestResult, "\(listing.tool) maximum page is \(largest.text.utf16.count)")
        #expect(listing.rows(largest) == listing.limits.upperBound, "\(listing.tool) maximum page was halved")
    }

    @Test("The first page names the second, and the second starts where the first ended", arguments: listings)
    func pagesChain(_ listing: Listing) async {
        let count = listing.defaultLimit * 2 + 1
        let first = await listing.call(count)
        #expect(first.text.contains("Showing 1–\(listing.defaultLimit) of \(count) \(listing.things). Pass offset=\(listing.defaultLimit) for the next page."))
        let second = await listing.call(count, ["offset": .int(listing.defaultLimit)])
        #expect(second.text.contains("Showing \(listing.defaultLimit + 1)–\(listing.defaultLimit * 2) of \(count) \(listing.things). Pass offset=\(listing.defaultLimit * 2) for the next page."))
        let last = await listing.call(count, ["offset": .int(listing.defaultLimit * 2)])
        #expect(last.text.contains("That is all."))
        #expect(listing.rows(last) == 1)
    }

    @Test("A limit one past either end is moved and reported; an offset past the end says so", arguments: listings)
    func limitEdges(_ listing: Listing) async {
        let high = listing.limits.upperBound
        let over = await listing.call(high + 3, ["limit": .int(high + 1)])
        #expect(over.text.hasPrefix("limit=\(high + 1) is outside 1–\(high); \(high) was used."))
        let under = await listing.call(high + 3, ["limit": .int(0)])
        #expect(under.text.hasPrefix("limit=0 is outside 1–\(high); 1 was used."))
        #expect(listing.rows(under) == 1)
        let past = await listing.call(3, ["offset": .int(50)])
        #expect(past.text.contains("offset=50 is past the end. That is all."))
        #expect(listing.rows(past) == 0)
    }

    @Test("A row far wider than the rest halves the page instead of reaching the guard")
    func widePageShrinks() async {
        let source = FakeSystemSource {
            $0.processes = (0..<30).map { index in
                var row = Sample.process(pid: index + 1, name: "p")
                row["pbsi_wide"] = .string(String(repeating: "w", count: 3000))
                return row
            }
        }
        let result = await call(ToolCatalog.processesName, ["sort_by": "pid", "limit": 30], source: source)
        #expect(result.text.utf16.count <= ToolStandard.longestResult)
        #expect(!result.text.contains("Cut at"))
        #expect(result.text.contains("Pass offset="))
    }

    private static func parent(arguments list: [String]) -> FakeSystemSource {
        FakeSystemSource {
            $0.details[10] = ["pbi_pid": 10, "pbi_uid": 501]
            $0.argumentsByPID[10] = list
        }
    }

    private static let manyArguments =
        ["/Applications/alpha"] + (0..<800).map { "--invented-option-\($0)=value-\($0)" }

    private func argumentWindow(_ text: String) throws -> String {
        let heading = try #require(text.range(of: "the environment is never read):\n"))
        return String(text[heading.upperBound...])
    }

    private func arguments(_ extra: [String: Value] = [:], of list: [String] = manyArguments) async -> ToolResult {
        await call(
            ToolCatalog.processName, ["pid": 10, "include_arguments": true].merging(extra) { _, new in new },
            source: Self.parent(arguments: list))
    }

    @Test("A long argument listing comes as one default window, announced before the data")
    func defaultWindow() async throws {
        let whole = SystemTools.argumentListing(Self.manyArguments)
        let size = ToolCatalog.defaultMaxCharacters
        #expect(whole.count > size)
        let result = await arguments()
        #expect(result.text.hasPrefix("Arguments: characters 1–\(size) of \(whole.count). Pass character_offset=\(size) for the rest.\n\n{"))
        #expect(try argumentWindow(result.text) == String(whole.prefix(size)))
    }

    @Test("Windows chain, and together they are the whole listing")
    func windowsChain() async throws {
        let whole = SystemTools.argumentListing(Self.manyArguments)
        var offset = 0
        var joined = ""
        while offset < whole.count {
            let result = await arguments(["character_offset": .int(offset), "max_characters": .int(7000)])
            let window = try argumentWindow(result.text)
            joined += window
            offset += window.count
        }
        #expect(joined == whole)
    }

    @Test("max_characters past its maximum is moved and reported, and a result never exceeds the longest")
    func windowBounds() async throws {
        let maximum = ToolCatalog.maxCharactersRange.upperBound
        let over = await arguments(["max_characters": .int(maximum + 1)])
        #expect(over.text.hasPrefix("max_characters=\(maximum + 1) is outside 1–\(maximum); \(maximum) was used.\n"))
        #expect(over.text.utf16.count <= ToolStandard.longestResult)
        let wide = (0..<300).map { _ in String(repeating: "👩‍👩‍👧", count: 100) }
        let heavy = await arguments(["max_characters": .int(maximum)], of: wide)
        #expect(heavy.text.utf16.count <= ToolStandard.longestResult)
    }

    @Test("Instructions and every description are within the limits, and state the constants the code enforces")
    func texts() {
        #expect(ToolStandard.overlongTexts(instructions: SystemMCPServer.instructions, catalog: ToolCatalog.all()).isEmpty)
        let process = ToolCatalog.all().first { $0.name == ToolCatalog.processesName }?.description ?? ""
        #expect(process.contains("Returns \(ToolCatalog.defaultProcessLimit) processes to a page"))
        #expect(SystemMCPServer.instructions.contains("\(SystemTools.defaultTimeout.components.seconds) seconds"))
    }

    @Test("Each schema states its range and default from the constants")
    func schemas() throws {
        let tool = try #require(ToolCatalog.all().first { $0.name == ToolCatalog.connectionsName })
        let limit = try #require(tool.inputSchema.objectValue?["properties"]?.objectValue?["limit"]?.objectValue)
        #expect(limit["maximum"]?.intValue == ToolCatalog.connectionLimitRange.upperBound)
        #expect(limit["default"]?.intValue == ToolCatalog.defaultConnectionLimit)
    }

    @Test("The longest page of child pids, with the widest argument window, still fits a result and says where it stops", arguments: [false, true])
    func largestChildPage(withArguments: Bool) async {
        let high = ToolCatalog.childLimitRange.upperBound
        let source = FakeSystemSource {
            $0.processes = (0..<(high + 50)).map { Sample.process(pid: 1000 + $0, name: String(repeating: "c", count: 60) + "\($0)", parent: 10) }
            $0.details[10] = ["pbi_pid": 10, "pbi_uid": 501, "pbi_comm": "parent"]
            $0.children[10] = (0..<(high + 50)).map { Int32(1000 + $0) }
            $0.argumentsByPID[10] = Self.manyArguments
        }
        var arguments: [String: Value] = ["pid": 10, "limit": .int(high)]
        if withArguments {
            arguments["include_arguments"] = true
            arguments["max_characters"] = .int(ToolCatalog.maxCharactersRange.upperBound)
        }
        let result = await call(ToolCatalog.processName, arguments, source: source)
        #expect(result.text.utf16.count <= ToolStandard.longestResult, "\(result.text.utf16.count)")
        #expect(!result.text.contains("Cut at"))
        #expect(result.text.contains("Showing 1–\(high) of \(high + 50) child pids. Pass offset=\(high) for the next page."))
        #expect((result.json["proc_listchildpids"]?.arrayValue?.count ?? 0) == high)
    }
}
