import Foundation

public protocol SystemSource: Sendable {
    func reading() -> Record

    func processTable() throws -> [Record]
    func processDetail(pid: Int32) throws -> Record?
    func childProcessIdentifiers(of pid: Int32) throws -> [Int32]
    func arguments(pid: Int32) throws -> [String]?
    func userName(userID: UInt32) -> String?
    func ownUserID() -> UInt32
    func processName(pid: Int32) -> String?
    func signature(pid: Int32) throws -> Record

    func machine() throws -> Record
    func networkInterfaces() throws -> [Record]
    func networkConfiguration() throws -> (store: [String: Record], proxies: Value)
    func volumes() throws -> [Record]
    func sockets(pid: Int32?) throws -> [Record]

    func powerSources() throws -> Record
    func powerAdapter() throws -> Record?
    func powerAssertions() throws -> (status: Record, byProcess: [Int32: [Value]])
    func scheduledPowerEvents() throws -> [Value]
    func thermal() throws -> Record
    func disks() throws -> [Record]
}

public enum SystemSourceError: Error, Equatable {
    case callFailed(function: String, code: Int32)
    case unexpectedShape(function: String)
    case notPublished(function: String)
}

extension Value {
    static func orFailure(_ read: () throws -> Value) -> Value {
        do {
            return try read()
        } catch SystemSourceError.callFailed(let function, let code) {
            return .string("not readable: \(function) failed (error code \(code))")
        } catch SystemSourceError.unexpectedShape(let function) {
            return .string("not readable: \(function) answered in an unexpected shape")
        } catch SystemSourceError.notPublished(let function) {
            return .string("not published by this Mac: \(function)")
        } catch {
            return .string("not readable: a system call failed")
        }
    }
}
