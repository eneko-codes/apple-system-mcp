import Foundation

public protocol SystemSource: Sendable {
    func reading() -> Record

    func processTable() throws -> [Record]
    func processDetail(pid: Int32) throws -> Record?
    func childProcessIdentifiers(of pid: Int32) -> [Int32]
    func arguments(pid: Int32) throws -> [String]?
    func userName(userID: UInt32) -> String?
    func processName(pid: Int32) -> String?

    func machine() throws -> Record
    func networkInterfaces() throws -> [Record]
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
}
