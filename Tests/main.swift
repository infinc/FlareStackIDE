import Foundation

var failures = 0
var checks = 0
var currentSuite = ""

func suite(_ name: String, _ body: () throws -> Void) {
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

textEncodingTests()
lineIndexTests()
versionTests()
updaterTests()
pluginTrustTests(root: root)
refactorTests()
refactorSafetyTests()
dependencyTests()
refactorPlanTests()
refactorWindowTests()
refactorTransactionTests()
safeSaveTests()
envDocumentTests()
ptyTests()
searchTests()
crashReportTests()
dapTests()
performanceTests()
editorConfigTests()
diffModelTests()
multiCursorTests()
menuKeysTests()
keyBindingsTests()
selectionExpansionTests()
lspProjectConfigTests()
toolchainTests(root: root)
fileSearchTests()
projectSnippetsTests()
projectPluginsTests()
themeGalleryTests()
testRunnerTests()
debuggerLaunchTests()
uiTests()
bigTabTests()
mapTests()
listUITests()
hostAPIUITests()
workerTests()
pluginCompatibilityTests()
pluginDevTests(root: root)
uiImprovementTests()
wallpaperTests()
indentGuidesTests()
stabilityTests()
agentTests()
for (name, body) in extraSuites { suite(name, body) }

print(failures == 0 ? "✓ \(checks) 件すべて成功" : "✗ \(failures) 件失敗（\(checks) 件中）")
exit(failures == 0 ? 0 : 1)
