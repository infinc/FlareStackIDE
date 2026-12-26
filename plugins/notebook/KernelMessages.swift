import Foundation

struct KernelMessage {
    let type: String
    let content: NotebookJSON
    var displayID: String?

    init(_ type: String, _ content: [String: Any], displayID: String? = nil) {
        self.type = type
        self.content = NotebookJSON(any: content)
        self.displayID = displayID ?? self.content["transient"]?["display_id"]?.string
    }
}

struct CellRun {
    static let limit = 20_000_000
    static let overflow = "（出力が 20 MB を超えたため、ここから先は記録していません）"
    var clearNext = false
    var recorded = 0
    var full = false
}

enum KernelMessages {
    static func apply(_ message: KernelMessage, to cell: inout NotebookCell, run: inout CellRun) -> Bool {
        switch message.type {
        case "execute_input":
            cell.count = message.content["execution_count"]?.int ?? cell.count
            return true
        case "clear_output":
            if case .bool(true)? = message.content["wait"] {
                run.clearNext = true
                return false
            }
            clear(&cell, &run)
            return true
        case "stream":
            guard let text = message.content["text"]?.joined, !text.isEmpty else { return false }
            if run.clearNext { clear(&cell, &run) }
            guard !run.full else { return true }
            let room = CellRun.limit - run.recorded, over = text.utf8.count > room
            let part = over ? prefix(text, room) : text
            let name = message.content["name"]?.string == "stderr" ? "stderr" : "stdout"
            if let last = cell.outputs.indices.last, cell.outputs[last].stream == name {
                cell.outputs[last].text += part
                cell.outputs[last].touched = true
            } else if !part.isEmpty {
                cell.outputs.append(NotebookOutput(stream: name, text: part))
            }
            run.recorded += part.utf8.count
            if over {
                run.recorded = CellRun.limit
                _ = admit(1, &cell, &run)
            }
            return true
        case "display_data", "execute_result":
            guard let data = message.content["data"], data.members != nil else { return false }
            guard admit(size(data), &cell, &run) else { return true }
            var members: [NotebookJSON.Member] = [.init(key: "data", value: normalized(data))]
            if message.type == "execute_result" { members.append(.init(key: "execution_count", value: message.content["execution_count"] ?? .null)) }
            members.append(.init(key: "metadata", value: message.content["metadata"] ?? .object([])))
            members.append(.init(key: "output_type", value: .string(message.type)))
            cell.outputs.append(NotebookOutput(raw: .object(members), displayID: message.displayID))
            return true
        case "error":
            guard admit(size(message.content), &cell, &run) else { return true }
            cell.outputs.append(NotebookOutput(raw: .object([
                .init(key: "ename", value: message.content["ename"] ?? .string("Error")), .init(key: "evalue", value: message.content["evalue"] ?? .string("")),
                .init(key: "output_type", value: .string("error")), .init(key: "traceback", value: message.content["traceback"] ?? .array([])),
            ])))
            return true
        case "oversize":
            run.recorded = CellRun.limit
            _ = admit(1, &cell, &run)
            return true
        default: return false
        }
    }

    static func update(_ message: KernelMessage, cell: inout NotebookCell) -> Bool {
        guard let id = message.displayID, let data = message.content["data"], data.members != nil else { return false }
        var changed = false
        for index in cell.outputs.indices where cell.outputs[index].displayID == id {
            cell.outputs[index].raw["data"] = normalized(data)
            cell.outputs[index].raw["metadata"] = message.content["metadata"] ?? .object([])
            changed = true
        }
        return changed
    }

    private static func clear(_ cell: inout NotebookCell, _ run: inout CellRun) {
        cell.outputs = []
        run = CellRun()
    }

    private static func admit(_ size: Int, _ cell: inout NotebookCell, _ run: inout CellRun) -> Bool {
        if run.clearNext { clear(&cell, &run) }
        guard !run.full else { return false }
        guard run.recorded + size <= CellRun.limit else {
            run.full = true
            cell.outputs.append(NotebookOutput(stream: "stderr", text: CellRun.overflow + "\n"))
            return false
        }
        run.recorded += size
        return true
    }

    private static func prefix(_ text: String, _ bytes: Int) -> String {
        var end = text.utf8.index(text.startIndex, offsetBy: bytes)
        while String.Index(end, within: text) == nil { end = text.utf8.index(before: end) }
        return String(text[..<end])
    }

    private static func size(_ value: NotebookJSON) -> Int {
        switch value {
        case .string(let text): return text.utf8.count
        case .array(let items): return items.reduce(2) { $0 + size($1) }
        case .object(let members): return members.reduce(2) { $0 + $1.key.utf8.count + size($1.value) }
        default: return 4
        }
    }

    private static func normalized(_ data: NotebookJSON) -> NotebookJSON {
        guard let members = data.members else { return data }
        return .object(members.map { member in
            guard let text = member.value.string, member.key.hasPrefix("text/") || member.key == "image/svg+xml" else { return member }
            return .init(key: member.key, value: .lines(text))
        })
    }
}

enum NotebookText {
    static let limit = 1_000_000

    static func display(_ text: String) -> (text: String, cut: Bool) {
        let cut = text.utf8.count > limit
        return (carriage(cut ? String(decoding: Array(text.utf8.prefix(limit)), as: UTF8.self) : text), cut)
    }

    static func carriage(_ text: String) -> String {
        guard text.utf8.contains(13) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard line.contains("\r") else { return String(line) }
            var shown: [Character] = []
            for part in line.split(separator: "\r", omittingEmptySubsequences: false) where !part.isEmpty {
                let next = Array(part)
                shown = next + shown.dropFirst(next.count)
            }
            return String(shown)
        }.joined(separator: "\n")
    }
}
