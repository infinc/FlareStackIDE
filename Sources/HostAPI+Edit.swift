import AppKit

extension HostAPI {
    static let toggleCommentEvent = Notification.Name("FlareStackIDE.toggleComment")

    static var focusedTextView: NSTextView? {
        if let view = NSApp.keyWindow?.firstResponder as? NSTextView, !view.isFieldEditor, view.window?.windowController is EditorWindowController {
            return view
        }
        return editor?.textView
    }

    static func selectedLines(in textView: NSTextView, path: String?) -> String? {
        let text = textView.string as NSString
        let selection = textView.selectedRange()
        var covered = selection
        if covered.length > 0, text.character(at: NSMaxRange(covered) - 1) == 0x0A { covered.length -= 1 }
        let range = text.lineRange(for: covered)
        let info: [String: Any] = [
            "path": path ?? "", "location": selection.location, "length": selection.length,
            "rangeLocation": range.location, "rangeLength": range.length, "text": text.substring(with: range),
            "endsWithNewline": selection.length > 0 && text.character(at: NSMaxRange(selection) - 1) == 0x0A,
        ]
        return (try? JSONSerialization.data(withJSONObject: info)).map { String(decoding: $0, as: UTF8.self) }
    }

    static func replace(in textView: NSTextView, range: NSRange, with text: String, selection: NSRange, undoName: String?) -> Int32 {
        let length = (textView.string as NSString).length
        guard textView.isEditable, range.location >= 0, range.length >= 0, NSMaxRange(range) <= length,
              textView.shouldChangeText(in: range, replacementString: text) else { return -1 }
        textView.textStorage?.replaceCharacters(in: range, with: text)
        textView.didChangeText()
        if let undoName, !undoName.isEmpty { textView.undoManager?.setActionName(undoName) }
        let after = (textView.string as NSString).length
        if selection.location >= 0, selection.length >= 0, NSMaxRange(selection) <= after { textView.setSelectedRange(selection) }
        return 0
    }
}

@_cdecl("flarestack_host_selected_lines")
func flarestackHostSelectedLines() -> UnsafeMutablePointer<CChar>? {
    guard let textView = HostAPI.focusedTextView, textView.isEditable else { return nil }
    let path = HostAPI.editor?.fileURL?.path
    return HostAPI.copy(HostAPI.selectedLines(in: textView, path: path))
}

@_cdecl("flarestack_host_replace_range")
func flarestackHostReplaceRange(_ location: Int32, _ length: Int32, _ text: UnsafePointer<CChar>?,
                                _ selectionLocation: Int32, _ selectionLength: Int32, _ undoName: UnsafePointer<CChar>?) -> Int32 {
    guard !HostAPI.callerRetired, let text = HostAPI.text(text), let textView = HostAPI.focusedTextView else { return -1 }
    return HostAPI.replace(in: textView, range: NSRange(location: Int(location), length: Int(length)), with: text,
                           selection: NSRange(location: Int(selectionLocation), length: Int(selectionLength)), undoName: HostAPI.text(undoName))
}
