import Foundation
import Testing

@testable import SystemMCPCore

@Suite("Process arguments")
struct ProcessArgumentsTests {
    private func buffer(
        argc: Int32? = nil, path: String = "/usr/bin/tool", arguments: [String],
        environment: [String] = ["SECRET_TOKEN=do-not-return", "HOME=/Users/user"], padding: Int = 3
    ) -> [UInt8] {
        var bytes = withUnsafeBytes(of: argc ?? Int32(arguments.count)) { Array($0) }
        bytes += Array(path.utf8) + [0] + [UInt8](repeating: 0, count: padding)
        for argument in arguments { bytes += Array(argument.utf8) + [0] }
        for variable in environment { bytes += Array(variable.utf8) + [0] }
        return bytes
    }

    @Test("Only argc arguments are returned and the environment is left alone")
    func parsesArgumentsNotEnvironment() {
        let parsed = ProcessArguments.parse(buffer(arguments: ["tool", "--flag", "value"]))
        #expect(parsed == ["tool", "--flag", "value"])
        #expect(parsed?.joined().contains("SECRET_TOKEN") == false)
    }

    @Test("A process with no arguments gives an empty list")
    func zeroArguments() {
        #expect(ProcessArguments.parse(buffer(argc: 0, arguments: [])) == [])
    }

    @Test("An argument that is empty is kept in its position")
    func emptyArgumentKeptInPlace() {
        #expect(ProcessArguments.parse(buffer(arguments: ["tool", "", "x"])) == ["tool", "", "x"])
    }

    @Test("A buffer cut short returns what it holds, and nonsense returns nothing")
    func malformedBuffers() {
        #expect(ProcessArguments.parse([]) == nil)
        #expect(ProcessArguments.parse([1, 0]) == nil)
        #expect(ProcessArguments.parse(buffer(argc: -4, arguments: ["a"])) == nil)
        #expect(ProcessArguments.parse(buffer(argc: 5000, arguments: ["a"], environment: [])) == ["a"])
        #expect(ProcessArguments.parse(buffer(argc: 3, arguments: ["only"], environment: [])) == ["only"])
    }
}
