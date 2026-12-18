import Foundation

public enum ProcessArguments {

    static let redacted = "<redacted>"

    public static func parse(_ buffer: [UInt8]) -> [String]? {
        let headerSize = MemoryLayout<Int32>.size
        guard buffer.count > headerSize else { return nil }
        let argumentCount = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argumentCount >= 0 else { return nil }

        var index = headerSize
        while index < buffer.count, buffer[index] != 0 { index += 1 }
        while index < buffer.count, buffer[index] == 0 { index += 1 }

        var arguments: [String] = []
        arguments.reserveCapacity(min(Int(argumentCount), buffer.count))
        while arguments.count < Int(argumentCount), index < buffer.count {
            let start = index
            while index < buffer.count, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }

    private static let secretWords: Set<String> = [
        "token", "tokens", "secret", "secrets", "password", "passwords", "passwd", "passphrase",
        "apikey", "credential", "credentials", "auth", "authorization", "bearer", "cookie",
        "key", "pass", "pwd", "pw", "passin", "passout", "pin", "jwt", "psk",
    ]

    private static let credentialFlags: Set<String> = ["-u", "--user", "--proxy-user", "-U"]

    private static let passwordShortFlagPrograms: Set<String> = [
        "mysql", "mysqldump", "mysqladmin", "mysqlimport", "mysqlcheck", "mysqlshow", "mariadb",
        "mariadb-dump", "mariadb-admin", "mariadb-import", "mariadb-check", "mariadb-show",
    ]

    static func looksSecret(name: String) -> Bool {
        let words = words(in: name)
        return words.contains(where: { secretWords.contains($0) })
    }

    static func words(in name: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previousWasLower = false
        for character in name {
            if character.isLetter || character.isNumber {
                if character.isUppercase && previousWasLower, !current.isEmpty {
                    words.append(current.lowercased())
                    current = ""
                }
                current.append(character)
                previousWasLower = character.isLowercase
            } else {
                if !current.isEmpty { words.append(current.lowercased()) }
                current = ""
                previousWasLower = false
            }
        }
        if !current.isEmpty { words.append(current.lowercased()) }
        return words
    }

    private enum Pending {
        case secret
        case userAndPassword
    }

    public static func redact(_ arguments: [String]) -> [String] {
        let program = arguments.first.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        let takesPasswordAfterShortFlag = passwordShortFlagPrograms.contains(program)
        var result: [String] = []
        result.reserveCapacity(arguments.count)
        var pending: Pending?

        for (position, argument) in arguments.enumerated() {
            if let waiting = pending {
                pending = nil
                if !looksLikeOption(argument) {
                    result.append(waiting == .secret ? redacted : maskUserAndPassword(argument))
                    continue
                }
            }
            guard position > 0 else {
                result.append(argument)
                continue
            }

            guard argument.hasPrefix("-"), argument.count > 1 else {
                result.append(maskText(argument))
                continue
            }

            if let equals = argument.firstIndex(of: "=") {
                let name = String(argument[..<equals])
                let value = String(argument[argument.index(after: equals)...])
                if looksSecret(name: name) || looksSecret(name: attachedPropertyName(name)) {
                    result.append("\(name)=\(redacted)")
                } else if credentialFlags.contains(name) {
                    result.append("\(name)=\(maskUserAndPassword(value))")
                } else {
                    result.append("\(name)=\(maskText(value))")
                }
                continue
            }

            if credentialFlags.contains(argument) {
                pending = .userAndPassword
                result.append(argument)
            } else if looksSecret(name: argument) || (takesPasswordAfterShortFlag && argument == "-p") {
                pending = .secret
                result.append(argument)
            } else if let attached = attachedValue(argument, passwordProgram: takesPasswordAfterShortFlag) {
                result.append(attached)
            } else {
                result.append(maskText(argument))
            }
        }
        return result
    }

    private static func attachedPropertyName(_ flag: String) -> String {
        guard flag.hasPrefix("-"), !flag.hasPrefix("--"), flag.count > 2 else { return flag }
        return String(flag.dropFirst(2))
    }

    private static func looksLikeOption(_ text: String) -> Bool {
        guard text.hasPrefix("-") else { return false }
        let name = text.prefix { $0 != "=" }.drop { $0 == "-" }
        return name.first?.isLetter == true && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func attachedValue(_ flag: String, passwordProgram: Bool) -> String? {
        guard flag.hasPrefix("-"), !flag.hasPrefix("--"), flag.count > 2 else { return nil }
        let letter = flag[flag.index(flag.startIndex, offsetBy: 1)]
        let rest = String(flag.dropFirst(2))
        switch letter {
        case "p":
            let isPort = rest.allSatisfy { $0.isNumber || $0 == ":" || $0 == "/" || $0 == "." }
            return passwordProgram || !isPort ? "-p\(redacted)" : nil
        case "u", "U":
            return "-\(letter)\(maskUserAndPassword(rest))"
        default:
            return nil
        }
    }

    static func maskUserAndPassword(_ text: String) -> String {
        guard let colon = text.firstIndex(of: ":") else { return text }
        return String(text[...colon]) + redacted
    }

    private static let assignment = expression(
        #"(?<![A-Za-z0-9_-])("[^"\\]*"|'[^'\\]*'|[A-Za-z_][A-Za-z0-9_.-]*)(\s*[:=]\s*)("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|(?i:(?:Bearer|Basic|Digest|Token|Negotiate|OAuth)\s+)?[^\s,;&)}\]"'?#]+)"#)

    private static let header = expression(#"^\s*([A-Za-z][A-Za-z0-9_-]*)\s*:\s*(?s:.+)$"#)

    private static let urlUserInfo = expression(#"(://[^/\s:@]*):([^/\s@]+)@"#)

    private static let tokenFormats = expression(
        #"(?<![A-Za-z0-9])(?:gh[pousr]_[A-Za-z0-9]{8,}|github_pat_[A-Za-z0-9_]{8,}|glpat-[A-Za-z0-9_-]{8,}|glptt-[A-Za-z0-9_-]{8,}|sk-[A-Za-z0-9_-]{8,}|(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{8,}|xox[abprs]-[A-Za-z0-9-]{8,}|xapp-[A-Za-z0-9-]{8,}|hf_[A-Za-z0-9]{8,}|npm_[A-Za-z0-9]{8,}|pypi-[A-Za-z0-9_-]{8,}|(?:AKIA|ASIA)[A-Z0-9]{12,}|AIza[A-Za-z0-9_-]{16,}|ya29\.[A-Za-z0-9._-]{8,}|eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]*)"#)

    private static func expression(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("The pattern \(pattern) is not a regular expression")
        }
    }

    static func maskText(_ text: String) -> String {
        let whole = NSRange(text.startIndex..., in: text)
        if let match = header.firstMatch(in: text, range: whole), let nameRange = Range(match.range(at: 1), in: text),
            looksSecret(name: String(text[nameRange]))
        {
            return "\(text[nameRange]): \(redacted)"
        }
        var masked = maskAssignments(in: text)
        masked = replacing(urlUserInfo, in: masked, with: "$1:\(redacted)@")
        return replacing(tokenFormats, in: masked, with: redacted)
    }

    private static func replacing(_ pattern: NSRegularExpression, in text: String, with template: String) -> String {
        pattern.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    private static func maskAssignments(in text: String) -> String {
        let whole = NSRange(text.startIndex..., in: text)
        var output = ""
        var cursor = text.startIndex
        for match in assignment.matches(in: text, range: whole) {
            guard let nameRange = Range(match.range(at: 1), in: text),
                let separatorRange = Range(match.range(at: 2), in: text),
                let valueRange = Range(match.range(at: 3), in: text)
            else { continue }
            output += text[cursor..<nameRange.lowerBound]
            let name = text[nameRange].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let value = String(text[valueRange])
            output += text[nameRange] + text[separatorRange]
            if looksSecret(name: name) {
                output += quoted(redacted, like: value)
            } else if let quote = value.first, quote == "\"" || quote == "'", value.count >= 2 {
                output += "\(quote)\(maskText(String(value.dropFirst().dropLast())))\(quote)"
            } else {
                output += value
            }
            cursor = valueRange.upperBound
        }
        return output + text[cursor...]
    }

    private static func quoted(_ replacement: String, like original: String) -> String {
        guard let quote = original.first, quote == "\"" || quote == "'", original.count >= 2 else { return replacement }
        return "\(quote)\(replacement)\(quote)"
    }
}
