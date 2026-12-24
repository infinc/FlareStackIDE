import AppKit

final class CAPIFeedList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    struct Item {
        let title: String
        let detail: String
        let path: String?
        let line: Int
        let json: String
    }

    let scroll = NSScrollView()
    private let table = NSTableView()
    var pick: ((Item) -> Void)?
    var items: [Item] = [] { didSet { table.reloadData() } }

    override init() {
        super.init()
        table.addTableColumn(NSTableColumn(identifier: .init("item")))
        table.headerView = nil
        table.rowHeight = 22
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
    }

    static func parse(_ json: String) -> [Item]? {
        guard let list = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] else { return nil }
        return list.compactMap { value in
            guard let title = value["title"] as? String else { return nil }
            let text = (try? JSONSerialization.data(withJSONObject: value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return Item(title: title, detail: value["detail"] as? String ?? "", path: value["path"] as? String,
                        line: max((value["line"] as? NSNumber)?.intValue ?? 1, 1), json: text)
        }
    }

    func select(_ row: Int) { if let item = items[safe: row] { pick?(item) } }

    @objc private func clicked() { select(table.clickedRow) }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let title = NSTextField.singleLine(item.title, font: .systemFont(ofSize: 12))
        let detail = NSTextField.singleLine(item.detail, font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
        let stack = NSStackView(views: [title, detail])
        stack.spacing = 8
        return stack
    }
}

@_cdecl("flarestack_host_log")
func flarestackHostLog(_ message: UnsafePointer<CChar>?) {
    guard let message = HostAPI.text(message), let plugin = HostAPI.caller(), PluginDev.isActive(plugin) else { return }
    PluginDevLog.add(plugin, message)
}

@_cdecl("flarestack_host_project_directory")
func flarestackHostProjectDirectory() -> UnsafeMutablePointer<CChar>? { HostAPI.copy(HostAPI.editor?.projectDirectory?.path) }

@_cdecl("flarestack_host_feed_list")
func flarestackHostFeedList(_ id: UnsafePointer<CChar>?, _ title: UnsafePointer<CChar>?, _ json: UnsafePointer<CChar>?,
                            _ callback: HostAPI.EventCallback?, _ context: UnsafeMutableRawPointer?) -> Int32 {
    guard let id = HostAPI.text(id), let plugin = HostAPI.caller(), let editor = HostAPI.editor,
          let addon = CAPIWindowAddon.addon(for: editor, plugin: plugin), let items = HostAPI.text(json).flatMap(CAPIFeedList.parse) else { return -1 }
    addon.show(list: id, title: HostAPI.text(title) ?? plugin, items: items) { [weak editor] item in
        if let path = item.path {
            editor?.openLocation(URL(fileURLWithPath: path), line: item.line, column: nil)
        } else if let callback {
            CAPIWatchdog.run(plugin) { item.json.withCString { callback(context, $0) } }
        }
    }
    return 0
}
