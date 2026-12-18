import Dispatch
import Foundation
import Testing

@testable import SystemMCPCore

@Suite("Timeout")
struct TimeoutTests {
    private let shortTimeout = Duration.milliseconds(200)

    @Test("A system call that blocks its thread is answered with a clear time-out error", .timeLimit(.minutes(1)))
    func blockedSystemCallIsAnswered() async {
        let gate = DispatchSemaphore(value: 0)
        let source = FakeSystemSource { $0.blockProcessTable = gate }
        defer { gate.signal(); gate.signal() }

        let result = await call(ToolCatalog.processesName, source: source, timeout: shortTimeout)
        #expect(result.isError)
        #expect(result.text == ToolError.timedOut(seconds: Int(shortTimeout.components.seconds)).message)
    }

    @Test("A call that finishes in time is untouched by the deadline")
    func fastCallIsUnaffected() async {
        let result = await call(ToolCatalog.statusName, source: FakeSystemSource(), timeout: shortTimeout)
        #expect(!result.isError)
        #expect(result.json["version"]?.stringValue == SystemMCPServer.version)
    }

    @Test("The time-out error states the limit in seconds")
    func messageStatesLimit() {
        #expect(
            ToolError.timedOut(seconds: 30).message.hasPrefix(
                "The call did not finish within 30 seconds and was abandoned. This server only reads, so nothing was changed."))
    }

    @Test("A time-out is logged as a kind, never with a payload")
    func kindCarriesNoPayload() {
        #expect(Diagnostics.kind(of: ToolError.timedOut(seconds: 30)) == "ToolError.timedOut")
    }
}
