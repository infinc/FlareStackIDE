import AppKit

var failures = 0
var checks = 0
var currentSuite = ""

func suite(_ name: String, _ body: () throws -> Void) {
    if let only = ProcessInfo.processInfo.environment["TEST_SUITE"], !name.contains(only) { return }
    currentSuite = name
    do { try body() } catch {
        failures += 1
        print("✗ [\(name)] 例外: \(error)")
    }
}

func check<T: Equatable>(_ actual: T, _ expected: T, _ label: String = "", file: StaticString = #fileID, line: UInt = #line) {
    checks += 1
    guard actual != expected else { return }
    failures += 1
    print("✗ [\(currentSuite)] \(file):\(line) \(label)\n    実際: \(actual)\n    期待: \(expected)")
}

func check(_ condition: Bool, _ label: String = "", file: StaticString = #fileID, line: UInt = #line) {
    check(condition, true, label, file: file, line: line)
}

func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("fs-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

RefactorTransaction.directory = FileManager.default.temporaryDirectory.appendingPathComponent("fs-tests-refactoring-\(getpid())")
let root = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? FileManager.default.currentDirectoryPath)

if let model = ProcessInfo.processInfo.environment["AGENT_LIVE"] {
    try agentLiveTest(model, root: root)
    exit(0)
}

setvbuf(stdout, nil, _IOLBF, 0)
if ProcessInfo.processInfo.environment["TEST_ONLY"] == "plugin-dev" {
    pluginDevTests(root: root)
    print(failures == 0 ? "✓ \(checks) 件すべて成功" : "✗ \(failures) 件失敗（\(checks) 件中）")
    exit(failures == 0 ? 0 : 1)
}

if ProcessInfo.processInfo.environment["TEST_ONLY"] == "notebook" {
    notebookTests()
    if let python = ProcessInfo.processInfo.environment["NOTEBOOK_PYTHON"] {
        notebookKernelTests(python: python, script: root.appendingPathComponent("plugins/notebook/bridge.py"))
    }
    print(failures == 0 ? "✓ \(checks) 件すべて成功" : "✗ \(failures) 件失敗（\(checks) 件中）")
    exit(failures == 0 ? 0 : 1)
}

if let kind = ProcessInfo.processInfo.environment["TEST_ONLY"].flatMap(DBKind.init(rawValue:)) {
    let env = ProcessInfo.processInfo.environment, prefix = kind == .postgres ? "PG" : "MYSQL"
    let live = DBLive(kind: kind, port: env["\(prefix)_PORT"].flatMap { Int($0) } ?? kind.port, user: env["\(prefix)_USER"] ?? "", database: env["\(prefix)_DATABASE"] ?? "",
                      password: env["\(prefix)_PASSWORD"] ?? "", authority: env["DB_CA"] ?? "")
    if let bad = env["DB_BAD_CERTIFICATE"] { databaseCertificateTests(live, expect: bad) } else { databaseLiveTests(live) }
    print(failures == 0 ? "✓ \(checks) 件すべて成功" : "✗ \(failures) 件失敗（\(checks) 件中）")
    exit(failures == 0 ? 0 : 1)
}

let suites: [() throws -> Void] = [
    { textEncodingTests() },
    { lineIndexTests() },
    { versionTests() },
    { updaterTests() },
    { pluginTrustTests(root: root) },
    { refactorTests() },
    { refactorSafetyTests() },
    { dependencyTests() },
    { refactorPlanTests() },
    { refactorWindowTests() },
    { refactorTransactionTests() },
    { safeSaveTests() },
    { envDocumentTests() },
    { ptyTests() },
    { searchTests() },
    { crashReportTests() },
    { dapTests() },
    { performanceTests() },
    { editorConfigTests() },
    { diffModelTests() },
    { multiCursorTests() },
    { menuKeysTests() },
    { keyBindingsTests() },
    { selectionExpansionTests() },
    { lspProjectConfigTests() },
    { toolchainTests(root: root) },
    { fileSearchTests() },
    { projectSnippetsTests() },
    { projectPluginsTests() },
    { themeGalleryTests() },
    { testRunnerTests() },
    { debuggerLaunchTests() },
    { uiTests() },
    { documentTests() },
    { workspaceEditTests() },
    { layoutTests() },
    { scopedSettingsTests() },
    { processTests() },
    { bigTabTests() },
    { mapTests() },
    { listUITests() },
    { hostAPIUITests() },
    { workerTests() },
    { pluginCompatibilityTests() },
    { pluginDevTests(root: root) },
    { uiImprovementTests() },
    { wallpaperTests() },
    { indentGuidesTests() },
    { stabilityTests() },
    { agentTests() },
    { notebookTests() },
    { databaseTests() },
] + extraSuites.map { entry in { suite(entry.0, entry.1) } }
let shard = (ProcessInfo.processInfo.environment["TEST_SHARD"] ?? "0/1").split(separator: "/").compactMap { Int($0) }
if shard.count == 2, shard[1] > 1 {
    NativePlugins.enabled = false
    _ = NSApplication.shared
}
for (index, body) in suites.enumerated() where shard.count == 2 && shard[1] > 0 && index % shard[1] == shard[0] { try body() }

print(failures == 0 ? "✓ \(checks) 件すべて成功" : "✗ \(failures) 件失敗（\(checks) 件中）")
exit(failures == 0 ? 0 : 1)
