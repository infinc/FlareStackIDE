import Foundation

func projectSnippetsTests() {
    suite("スニペット: プロジェクトの定義") {
        func snippet(_ trigger: String, _ body: String, _ languages: [String] = []) -> Snippet {
            var item = Snippet()
            item.trigger = trigger
            item.body = body
            item.languages = languages
            return item
        }
        let user = [snippet("fn", "user")]
        let project = [snippet("fn", "project"), snippet("log", "project-log"), snippet("only", "swift", ["swift"])]
        let builtin = [snippet("fn", "builtin"), snippet("log", "builtin-log"), snippet("if", "builtin-if")]
        let merged = SnippetMerge.merge(user: user, project: project, builtin: builtin, ext: "py")
        check(merged.map(\.body), ["user", "project-log", "builtin-if"], "利用者 → プロジェクト → 同梱の順で、同じトリガーは先を優先")
        check(SnippetMerge.merge(user: [], project: project, builtin: [], ext: "swift").map(\.trigger), ["fn", "log", "only"], "言語が合えば入る")
        check(SnippetMerge.merge(user: [snippet("a", "1"), snippet("a", "2")], project: [], builtin: [], ext: "py").count, 2, "同じ層の同じトリガーは残す")
        check(SnippetMerge.merge(user: [snippet("x", "")], project: [], builtin: [], ext: "py").count, 0, "本文が空なら入れない")
        check(ProjectSnippets.parse(Data("[{\"trigger\":\"t\",\"body\":\"b\"}]".utf8)).first?.trigger, "t", "JSON を読む")
        check(ProjectSnippets.parse(Data("{".utf8)).count, 0, "壊れた JSON は空")
        check(ProjectSnippets.load(root: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")).count, 0, "ファイルがなければ空")
    }
}
