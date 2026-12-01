import Foundation

func updaterTests() {
    suite("Updater") {
        func pick(_ names: [String], _ arch: String) -> String? {
            let assets = names.map { Release.Asset(name: $0, browser_download_url: URL(string: "https://example.com/\($0)")!) }
            return Release.dmg(in: assets, arch: arch)?.name
        }
        let split = ["FlareStackIDE-1.5.0-arm64-debug.dmg", "FlareStackIDE-1.5.0-x86_64.dmg", "FlareStackIDE-1.5.0-arm64.dmg", "FlareStackIDE-1.5.0-arm64.dmg.sig"]
        check(pick(split, "arm64"), "FlareStackIDE-1.5.0-arm64.dmg")
        check(pick(split, "x86_64"), "FlareStackIDE-1.5.0-x86_64.dmg")
        let legacy = ["FlareStackIDE-1.4.0-debug.dmg", "FlareStackIDE-1.4.0.dmg", "FlareStackIDE-1.4.0.dmg.sig"]
        check(pick(legacy, "arm64"), "FlareStackIDE-1.4.0.dmg", "arm64 は無印に戻る")
        check(pick(legacy, "x86_64"), nil, "x86_64 は無印を使わない")
        check(pick(["FlareStackIDE-1.5.0.dmg", "FlareStackIDE-1.5.0-arm64.dmg"], "arm64"), "FlareStackIDE-1.5.0-arm64.dmg", "CPU 別を優先")
        check(pick(["FlareStackIDE-1.5.0-x86_64.dmg", "FlareStackIDE-1.5.0-arm64-debug.dmg"], "arm64"), nil, "他 CPU と debug は選ばない")
        check(pick(["FlareStackIDE-1.5.0-arm64.dmg"], "x86_64"), nil)
    }
}
