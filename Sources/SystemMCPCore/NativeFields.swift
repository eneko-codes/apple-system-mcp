import CoreFoundation
import Foundation

public enum NativeFields {

    public static func record<Structure>(of structure: Structure) -> Record {
        guard case .object(let fields) = value(structure) ?? .null else { return [:] }
        return fields
    }

    static func value(_ any: Any) -> Value? {
        if let flag = any as? Bool { return .bool(flag) }
        if let integer = any as? any BinaryInteger { return integerValue(integer) }
        if let number = any as? Double { return .double(number) }
        if let number = any as? Float { return .double(Double(number)) }
        let mirror = Mirror(reflecting: any)
        switch mirror.displayStyle {
        case .tuple:
            let elements = mirror.children.map(\.value)
            if !elements.isEmpty, elements.allSatisfy({ $0 is Int8 }) {
                let bytes = elements.compactMap { $0 as? Int8 }.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                return .string(String(decoding: bytes, as: UTF8.self))
            }
            if !elements.isEmpty, elements.allSatisfy({ $0 is UInt8 }) {
                return .string(elements.compactMap { $0 as? UInt8 }.map { String(format: "%02x", $0) }.joined())
            }
            return .array(elements.compactMap(value))
        case .struct:
            var fields: Record = [:]
            for child in mirror.children {
                guard let label = child.label, !label.contains("reserved"), !label.contains("rfu") else { continue }
                if let converted = value(child.value) { fields[label] = converted }
            }
            return .object(fields)
        default:
            return nil
        }
    }

    static func integerValue(_ integer: any BinaryInteger) -> Value {
        if let exact = Int(exactly: integer) { return .int(exact) }
        return .string(String(integer))
    }

    public static func value(coreFoundation any: Any?, excluding isExcluded: (String) -> Bool = { _ in false }) -> Value {
        switch any {
        case nil:
            return .null
        case let text as String:
            return .string(text)
        case let date as Date:
            return .string(timestamp(date))
        case let data as Data:
            return .string(data.map { String(format: "%02x", $0) }.joined())
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            if CFNumberIsFloatType(number) { return .double(number.doubleValue) }
            let signed = number.int64Value
            if NSNumber(value: signed).isEqual(to: number) { return .int(Int(signed)) }
            return .string(String(number.uint64Value))
        case let items as [Any]:
            return .array(items.map { value(coreFoundation: $0, excluding: isExcluded) })
        case let dictionary as NSDictionary:
            var fields: Record = [:]
            for (key, entry) in dictionary {
                let name = (key as? String) ?? (key as? NSNumber).map { "\($0)" } ?? "\(key)"
                if isExcluded(name) { continue }
                fields[name] = value(coreFoundation: entry, excluding: isExcluded)
            }
            return .object(fields)
        default:
            return .string(String(describing: any!))
        }
    }

    public static func record(coreFoundation any: Any?, excluding isExcluded: (String) -> Bool = { _ in false }) -> Record {
        value(coreFoundation: any, excluding: isExcluded).objectValue ?? [:]
    }

    public static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        formatter.formatOptions = [.withInternetDateTime, .withColonSeparatorInTimeZone]
        return formatter.string(from: date)
    }

    public static func json(_ value: Value) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8)
        else { return "null" }
        return text
    }
}
