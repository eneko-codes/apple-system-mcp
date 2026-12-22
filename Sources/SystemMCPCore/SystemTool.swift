import Foundation

struct SystemTool: Sendable {
    let tool: Tool
    let run: @Sendable (SystemTools, Record, Arguments) throws -> SystemReply

    init(_ tool: Tool, run: @escaping @Sendable (SystemTools, Record, Arguments) throws -> SystemReply) {
        self.tool = tool
        self.run = run
    }
}

extension Tool.Annotations {
    static let readOnly = Tool.Annotations(
        readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)
}

enum Schema {

    static func object(properties: [String: Value], required: [String] = []) -> Value {
        var schema: [String: Value] = [
            "type": .string("object"),
            "properties": .object(properties),
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        schema["additionalProperties"] = .bool(false)
        return .object(schema)
    }

    static func string(_ description: String) -> Value {
        .object(["type": .string("string"), "description": .string(description)])
    }

    static func integer(
        _ description: String, range: ClosedRange<Int>, default def: Int? = nil
    ) -> Value {
        var schema: [String: Value] = [
            "type": .string("integer"), "description": .string(description),
            "minimum": .int(range.lowerBound), "maximum": .int(range.upperBound),
        ]
        if let def { schema["default"] = .int(def) }
        return .object(schema)
    }

    static func boolean(_ description: String, default def: Bool) -> Value {
        .object([
            "type": .string("boolean"), "description": .string(description),
            "default": .bool(def),
        ])
    }

    static func choice(_ description: String, _ values: [String], default def: String)
        -> Value
    {
        .object([
            "type": .string("string"), "enum": .array(values.map { .string($0) }),
            "default": .string(def), "description": .string(description),
        ])
    }

    static func limit(_ things: String, range: ClosedRange<Int>, default def: Int) -> Value {
        integer("Number of \(things) to list.", range: range, default: def)
    }

    static let offset = integer(
        "Number of rows to skip.",
        range: ToolCatalog.offsetRange, default: 0)
}
