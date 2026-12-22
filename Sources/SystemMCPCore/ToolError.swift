import Foundation
import Security

public enum ToolError: Error, Equatable {
    case missingArgument(String)
    case badArgument(name: String, reason: String)
    case unknownTool(String)
    case processNotFound(pid: Int32)
    case argumentsUnreadable(pid: Int32, name: String, reason: String)
    case signatureUnreadable(pid: Int32, name: String, function: String, code: Int32)
    case systemFailure(function: String, code: Int32)
    case timedOut(seconds: Int)
    case unknownArgument(name: String, tool: String, taken: [String])

    public var objects: [TouchedObject] {
        switch self {
        case .processNotFound(let pid): return [TouchedObject(name: "pid \(pid)", identifier: String(pid))]
        case .argumentsUnreadable(let pid, let name, _):
            return [TouchedObject(name: name, identifier: String(pid))]
        case .signatureUnreadable(let pid, let name, _, _):
            return [TouchedObject(name: name, identifier: String(pid))]
        default: return []
        }
    }

    public var message: String {
        switch self {
        case .timedOut(let seconds):
            return """
                The call did not finish within \(seconds) seconds and was abandoned. This \
                server only reads, so nothing was changed.

                A system call may be waiting on something that is not answering, or macOS may be \
                showing the user a permission dialog. Try again, \
                with a narrower filter if the tool takes one; system_status says whether the server still answers \
                at all.
                """

        case .missingArgument(let name):
            return "Missing required argument '\(name)'."

        case .badArgument(let name, let reason):
            return "Argument '\(name)' is not valid: \(reason)"

        case .unknownTool(let name):
            return "'\(ToolStandard.echo(name))' is not a tool of this server."

        case .unknownArgument(let name, let tool, let taken):
            let list = taken.isEmpty ? "It takes no arguments." : "It takes: \(taken.joined(separator: ", "))."
            return "'\(ToolStandard.echo(name))' is not an argument of \(tool). \(list)"

        case .processNotFound(let pid):
            return """
                No process with pid \(pid) exists right now.

                Process ids are reused and go stale quickly: the process may have exited \
                since system_list_processes listed it. List again and use the pid it shows now.
                """

        case .argumentsUnreadable(_, _, let reason):
            return "\(reason) system_get_process still reads its path and owner."

        case .signatureUnreadable(let pid, let name, let function, let code):
            let reason = SecCopyErrorMessageString(code, nil) as String? ?? "error code \(code)"
            return """
                macOS did not give the signature of \(name) (pid \(pid)): \(function) answered "\(reason)". \
                This does not say that the program is unsigned. Its file may have been moved, replaced or deleted since it \
                started, or macOS may be keeping this server out of the folder that holds it: the user can allow that \
                folder in System Settings > Privacy & Security > Files & Folders. system_get_process shows the path.
                """

        case .systemFailure(let function, let code):
            return """
                The system call \(function) failed (error code \(code)).

                This server only reads, so nothing was changed. If it keeps failing, \
                system_status reports what this server can currently read.
                """
        }
    }
}
