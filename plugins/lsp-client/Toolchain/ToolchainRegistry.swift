import Foundation

struct ToolDownload: Codable {
    let url: String
    let size: Int
    let sha256: String
}

struct ToolLaunch: Codable {
    let bin: String
    let args: [String]
    var runner: String?
}

struct ToolSpec: Codable {
    let id: String
    let name: String
    let kind: String
    var server: String?
    let version: String
    let source: String
    let format: String
    var strip: Int?
    var npm: String?
    var module: String?
    var requires: [String]?
    var minimum: [String: String]?
    let bin: [String: String]
    var arch: [String: ToolDownload]?
    var launch: ToolLaunch?

    static var currentArch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    var download: ToolDownload? { arch?[Self.currentArch] }
}

struct ToolRegistry: Codable {
    let tools: [ToolSpec]

    static func load(_ url: URL) -> ToolRegistry {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ToolRegistry.self, from: $0) } ?? ToolRegistry(tools: [])
    }

    func tool(_ id: String) -> ToolSpec? { tools.first { $0.id == id } }
    func tool(server: String) -> ToolSpec? { tools.first { $0.server == server } }
}

struct ToolRecord: Codable {
    let id: String
    let version: String
    let bin: [String: String]
    let requires: [String]
    var goVersion: String?

    static let file = ".toolchain.json"
}

struct ToolError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}
