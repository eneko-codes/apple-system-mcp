import Darwin
import Foundation

enum SystemCalls {

    static func string(fromCChars characters: [CChar]) -> String {
        String(
            decoding: characters.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func sysctlInteger<Value: FixedWidthInteger>(_ name: String) throws -> Value {
        var value: Value = 0
        var size = MemoryLayout<Value>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else {
            throw SystemSourceError.callFailed(function: "sysctlbyname(\(name))", code: errno)
        }
        return value
    }

    static func sysctlString(_ name: String) throws -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else {
            throw SystemSourceError.callFailed(function: "sysctlbyname(\(name))", code: errno)
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else {
            throw SystemSourceError.callFailed(function: "sysctlbyname(\(name))", code: errno)
        }
        return string(fromCChars: buffer)
    }

    static func sysctlStructure<Value: BitwiseCopyable>(_ name: String, initial: Value) throws
        -> Value
    {
        var value = initial
        var size = MemoryLayout<Value>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == MemoryLayout<Value>.size
        else {
            throw SystemSourceError.callFailed(function: "sysctlbyname(\(name))", code: errno)
        }
        return value
    }
}
