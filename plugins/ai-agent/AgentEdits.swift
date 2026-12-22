import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class AgentEdits {
    private let root: AgentRoot
    private(set) var drafts: [AgentEdit] = []

    init(root: AgentRoot) { self.root = root }

    var isEmpty: Bool { drafts.isEmpty }
    func draft(_ relative: String) -> AgentEdit? { drafts.first { $0.relative == relative } }
    func discard() { drafts = [] }

    func replace(_ relative: String, old: String, new: String) throws {
        guard !old.isEmpty else { throw AgentFileError(kind: .unreadable, message: "old_string が空です。") }
        let base = draft(relative)
        let text: String, format: TextFormat, original: Data?, hash: String?
        if let base {
            (text, format, original, hash) = (base.proposedText, base.format, base.original, base.originalHash)
        } else {
            let data = try root.read(relative)
            guard !data.prefix(4096).contains(0) || TextFile.read(data) != nil, let file = TextFile.read(data) else {
                throw AgentFileError(kind: .unreadable, message: "テキストとして開けません。")
            }
            guard try TextFile.encode(file.text, format: file.format) == data else {
                throw AgentFileError(kind: .unreadable, message: "改行か文字コードが混在しているため、安全に編集できません。")
            }
            (text, format, original, hash) = (file.text, file.format, data, AgentRoot.hash(data))
        }
        let source = text as NSString
        let first = source.range(of: old, options: .literal)
        guard first.location != NSNotFound else { throw AgentFileError(kind: .missing, message: "old_string が見つかりません。read_file で今の内容を確かめてください。") }
        let after = NSRange(location: first.location + 1, length: source.length - first.location - 1)
        guard source.range(of: old, options: .literal, range: after).location == NSNotFound else {
            throw AgentFileError(kind: .conflict, message: "old_string が複数の場所に一致します。前後の行を含めて1か所に絞ってください。")
        }
        try stage(relative, text: source.replacingCharacters(in: first, with: new), format: format, original: original, hash: hash)
    }

    func create(_ relative: String, content: String) throws {
        guard draft(relative) == nil, !root.exists(relative) else {
            throw AgentFileError(kind: .exists, message: "同じ名前のファイルが既にあります。edit_file を使ってください。")
        }
        try stage(relative, text: content, format: TextFormat(), original: nil, hash: nil)
    }

    private func stage(_ relative: String, text: String, format: TextFormat, original: Data?, hash: String?) throws {
        let data = try TextFile.encode(text, format: format)
        guard data.count <= AgentRoot.maxFileSize else { throw AgentFileError(kind: .tooLarge, message: "ファイルが大きすぎます。") }
        let edit = AgentEdit(path: root.url(relative), relative: relative, originalHash: hash, original: original, proposedContent: data, format: format)
        if let index = drafts.firstIndex(where: { $0.relative == relative }) { drafts[index] = edit } else { drafts.append(edit) }
        if !edit.isNew, data == original { drafts.removeAll { $0.relative == relative } }
    }

    struct Outcome {
        var applied: [AgentEdit] = []
        var rejected: [AgentEdit] = []
        var failed: [(edit: AgentEdit, message: String)] = []

        var note: String {
            var lines: [String] = []
            if !applied.isEmpty { lines.append("Applied after user approval: " + applied.map(\.relative).joined(separator: ", ")) }
            if !rejected.isEmpty { lines.append("Rejected by the user, not applied: " + rejected.map(\.relative).joined(separator: ", ")) }
            for item in failed { lines.append("Could not apply, file unchanged: \(item.edit.relative) - \(item.message)") }
            return lines.joined(separator: "\n")
        }
    }

    func finish(accepting: Set<String>) -> Outcome {
        var outcome = Outcome()
        for edit in drafts {
            guard accepting.contains(edit.relative) else {
                outcome.rejected.append(edit)
                continue
            }
            do {
                try root.apply(edit)
                outcome.applied.append(edit)
            } catch { outcome.failed.append((edit, error.localizedDescription)) }
        }
        drafts = []
        return outcome
    }
}
