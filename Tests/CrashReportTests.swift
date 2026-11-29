import Foundation

func crashReportTests() {
    suite("CrashReport.redact") {
        let home = "/Users/alice"
        let r = { (text: String) in CrashReport.redact(text, home: home) }
        check(r("/Users/alice/Library/x.dylib"), "~/…/x.dylib", "ホームは ~ にして途中を伏せる")
        check(r("open /Users/bob/notes.txt failed"), "open /Users/…/notes.txt failed", "ほかの利用者の名前を伏せる")
        check(r("at /Users/alice/work/secret-app/Sources/main.swift:12"), "at ~/…/main.swift:12", "プロジェクトのフォルダを伏せる")
        check(r("at /opt/code/secret-app/main.swift:3"), "at /…/main.swift:3", "ホームの外のプロジェクト")
        check(!r("/Volumes/Disk/client-x/report.pdf").contains("client-x"), "外部ディスクのフォルダ名を伏せる")
        check(!r("/private/var/folders/ab/T/xyz/file").contains("ab/T"), "一時フォルダを伏せる")
        check(r("/System/Library/Frameworks/AppKit.framework/AppKit"), "/System/Library/Frameworks/AppKit.framework/AppKit", "システムのパスは残す")
        check(r("/usr/lib/libobjc.A.dylib"), "/usr/lib/libobjc.A.dylib")
        check(r("token ghp_abcdefghijklmnopqrstuvwxyz0123"), "token [伏せ字]", "GitHub のトークン")
        check(!r("github_pat_11ABCDEFG0123456789_abcdefghijklmnop").contains("ABCDEFG"), "細かい権限のトークン")
        check(r("Authorization: Bearer abc.def-ghi"), "Authorization: Bearer [伏せ字]")
        check(r("url?token=s3cr3t&x=1"), "url?token=[伏せ字]&x=1", "クエリのトークン")
        check(r("password: hunter2"), "password: [伏せ字]")
        check(r("AKIAABCDEFGHIJKLMNOP"), "[伏せ字]", "AWS のキー")
        check(r("mail alice@example.com now"), "mail [メール] now", "メールアドレス")
        check(r("FSPlugin_lines.LineNumberRuler.draw(_:) + 120"), "FSPlugin_lines.LineNumberRuler.draw(_:) + 120", "関数名は変えない")
        check(r("lines/plugin.dylib  closure #1"), "lines/plugin.dylib  closure #1", "相対のプラグイン名は残す")
    }
}
