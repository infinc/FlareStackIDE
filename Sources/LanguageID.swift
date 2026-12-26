import Foundation

enum LanguageID {
    static let plaintext = "plaintext"

    static let table: [String: String] = [
        "py": "python", "pyi": "python", "pyw": "python",
        "ts": "typescript", "mts": "typescript", "cts": "typescript", "tsx": "typescriptreact",
        "js": "javascript", "mjs": "javascript", "cjs": "javascript", "jsx": "javascriptreact",
        "swift": "swift", "rs": "rust", "go": "go",
        "c": "c", "h": "c", "cpp": "cpp", "cc": "cpp", "cxx": "cpp", "hpp": "cpp", "hh": "cpp", "hxx": "cpp",
        "m": "objective-c", "mm": "objective-cpp",
        "rb": "ruby", "rake": "ruby", "php": "php", "sh": "shellscript", "bash": "shellscript", "zsh": "shellscript", "lua": "lua",
        "html": "html", "htm": "html", "css": "css", "scss": "scss", "less": "less", "json": "json", "jsonc": "jsonc",
        "yaml": "yaml", "yml": "yaml", "toml": "toml", "xml": "xml", "md": "markdown", "markdown": "markdown", "sql": "sql",
        "java": "java", "kt": "kotlin", "kts": "kotlin", "cs": "csharp", "dart": "dart", "vue": "vue", "svelte": "svelte",
    ]

    static let names = ["dockerfile": "dockerfile", "makefile": "makefile", "gemfile": "ruby", "rakefile": "ruby"]

    static func of(_ url: URL) -> String {
        table[url.pathExtension.lowercased()] ?? names[url.lastPathComponent.lowercased()] ?? plaintext
    }

    static var all: [String] { Set(table.values).union(names.values).union([plaintext]).sorted() }
}
