import Foundation

func lspProjectConfigTests() {
    suite("LSP: プロジェクトの設定") {
        let json = """
        {"python": {"command": "pylsp --verbose", "args": ["-v"], "initializationOptions": {"a": 1},
                    "settings": {"python": {"analysis": {"typeCheckingMode": "strict"}}, "flat.key": 3}},
         "go": {"command": ""}}
        """.data(using: .utf8)!
        let python = LSPProjectConfig.entry(from: json, server: "python")
        check(python?.command ?? [], ["pylsp", "--verbose", "-v"], "command と args をつなげる")
        check((python?.initializationOptions as? [String: Any])?["a"] as? Int, 1, "initializationOptions を渡す")
        check(python?.setting(section: "python.analysis.typeCheckingMode") as? String, "strict", "ドット区切りの項目を辿る")
        check(python?.setting(section: "flat.key") as? Int, 3, "ドットを含む名前そのままのキーも読める")
        check(python?.setting(section: "none.here") is NSNull, true, "なければ null")
        check((python?.setting(section: nil) as? [String: Any])?.count, 2, "項目の指定がなければ全体")
        let go = LSPProjectConfig.entry(from: json, server: "go")
        check(go?.command == nil, true, "空の command は無視")
        check(LSPProjectConfig.entry(from: json, server: "rust") == nil, true, "書いてない言語は nil")
        check(LSPProjectConfig.entry(from: Data("{".utf8), server: "python") == nil, true, "壊れた JSON は nil")
        check(LSPProjectConfig.entry(from: LSPProjectConfig.template.data(using: .utf8)!, server: "python")?.command == nil, true, "雛形は何も上書きしない")
    }
    suite("LSP: 応答なしの検出") {
        let now = Date()
        check(LSPStall.isStalled([:], now: now), false, "待っている要求がなければ止まっていない")
        check(LSPStall.isStalled([1: now.addingTimeInterval(-9)], now: now), false, "9秒はまだ待つ")
        check(LSPStall.isStalled([1: now.addingTimeInterval(-1), 2: now.addingTimeInterval(-10)], now: now), true, "10秒で止まっていると見なす")
    }
}
