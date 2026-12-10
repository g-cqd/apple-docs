import AppleDocsCommands
import AppleDocsMCP
import ArgumentParser
import Foundation

/// `apple-docs mcp` command group (`stdio` default, plus `serve` for Streamable HTTP and `install` for client configs).
struct MCPSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run the MCP JSON-RPC 2.0 server (stdio by default, 'serve' for HTTP, 'install' for client configs).",
        subcommands: [MCPStdioSubcommand.self, MCPServeSubcommand.self, MCPInstallSubcommand.self],
        defaultSubcommand: MCPStdioSubcommand.self
    )
}

private struct MCPStdioSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stdio",
        abstract: "Run the MCP JSON-RPC 2.0 server over stdio."
    )

    @Option(name: .long, help: "Override corpus database path.") var db: String?

    func run() async throws {
        let dispatcher = MCPServerDispatcher(databasePath: db ?? CorpusPaths.defaultDatabasePath())
        do {
            try await MCPStdioTransport.run(dispatcher: dispatcher)
            await dispatcher.close()
        } catch {
            await dispatcher.close()
            throw error
        }
    }
}

private struct MCPServeSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "serve",
        abstract: "Serve MCP over Streamable HTTP (POST /mcp) via g-cqd/AemiHTTP."
    )

    @Option(name: .long, help: "Additional allowed Origin headers.") var allowOrigin: [String] = []
    @OptionGroup var server: ServeCLIOptions

    func run() async throws {
        let dispatcher = MCPServerDispatcher(
            databasePath: server.resolvedDatabasePath,
            maxReaders: server.resolvedReaders,
            highMemory: server.highMemory,
            cacheCapacity: server.highMemory ? 16_384 : 256
        )
        if server.highMemory {
            dispatcher.prewarm(prewarmCorpus: true)
        }
        try await MCPHTTPServer.serve(
            dispatcher: dispatcher,
            host: server.host,
            port: server.port ?? 3_133,
            allowedOrigins: Set(allowOrigin.map { $0.lowercased() }),
            options: try server.makeServerOptions()
        )
    }
}

private struct MCPInstallSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Print or write an MCP client configuration snippet (claude, cursor, codex, or remote HTTP)."
    )

    @Option(name: .long, help: "Target client: claude, cursor, codex, or http (default: claude).")
    var client = "claude"

    @Option(name: .long, help: "Override executable path (default: current apple-docs binary).")
    var binary: String?

    @Option(name: .long, help: "Optional database path passed via --db.")
    var db: String?

    @Option(name: .long, help: "Remote Streamable HTTP MCP URL (used when --client http).")
    var url = "http://127.0.0.1:3133/mcp"

    @Flag(name: .long, help: "Write directly to the client's config file instead of printing to stdout.")
    var write = false

    func run() throws {
        let exe = binary ?? ProcessInfo.processInfo.arguments.first ?? "apple-docs"
        var args = ["mcp", "stdio"]
        if let db { args += ["--db", db] }

        let target = client.lowercased()
        let snippet: String
        let defaultPath: String?
        switch target {
            case "http":
                snippet = """
                    {
                      "mcpServers": {
                        "apple-docs": {
                          "type": "http",
                          "url": "\(url)"
                        }
                      }
                    }
                    """
                defaultPath = nil
            case "codex":
                let argList = args.map { "\"\($0)\"" }.joined(separator: ", ")
                snippet = """
                    [mcp_servers.apple-docs]
                    command = "\(exe)"
                    args = [\(argList)]
                    """
                defaultPath = "~/.codex/config.toml"
            case "cursor":
                snippet = Self.jsonSnippet(command: exe, args: args)
                defaultPath = "~/.cursor/mcp.json"
            default:
                snippet = Self.jsonSnippet(command: exe, args: args)
                #if os(macOS)
                    defaultPath = "~/Library/Application Support/Claude/claude_desktop_config.json"
                #else
                    defaultPath = "~/.config/Claude/claude_desktop_config.json"
                #endif
        }

        if write, let path = defaultPath {
            let expanded = (path as NSString).expandingTildeInPath
            let fileURL = URL(fileURLWithPath: expanded)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data((snippet + "\n").utf8).write(to: fileURL, options: .atomic)
            print("Wrote MCP config for \(target) to \(fileURL.path)")
        } else {
            if let path = defaultPath {
                print("# Suggested path: \(path)")
            }
            print(snippet)
        }
    }

    private static func jsonSnippet(command: String, args: [String]) -> String {
        let argList = args.map { "\"\($0)\"" }.joined(separator: ", ")
        return """
            {
              "mcpServers": {
                "apple-docs": {
                  "command": "\(command)",
                  "args": [\(argList)]
                }
              }
            }
            """
    }
}
