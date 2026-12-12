import AppleDocsCommands
import ArgumentParser
import Foundation

/// `apple-docs config` subcommand group (`show`, `init`, `path`, `get`, `set`, `unset`).
struct ConfigSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Inspect or update user configuration (~/.config/apple-docs/config.json).",
        subcommands: [
            ConfigShowSubcommand.self,
            ConfigInitSubcommand.self,
            ConfigPathSubcommand.self,
            ConfigGetSubcommand.self,
            ConfigSetSubcommand.self,
            ConfigUnsetSubcommand.self
        ],
        defaultSubcommand: ConfigShowSubcommand.self
    )
}

private struct ConfigShowSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Print effective configuration values."
    )

    @Flag(name: .long, help: "Emit JSON.") var json = false

    func run() throws {
        let cfg = AppleDocsUserConfig.load()
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(cfg), as: UTF8.self))
            return
        }
        print("config:               \(AppleDocsUserConfig.configPath())")
        print("remote:               \(cfg.remote ?? "(not set)")")
        print("offline:              \(cfg.offline)")
        print("prefer-local-db:      \(cfg.preferLocalDatabase)")
        print("remote-timeout:       \(cfg.remoteTimeoutSeconds)s")
        print("cache-ttl:            \(cfg.cacheTTLSeconds)s")
        print("default-scope:        \(cfg.defaultScope)")
        print("default-limit:        \(cfg.defaultLimit)")
        print("local-boost:          \(cfg.localBoost)")
        print("auto-sync-project:    \(cfg.autoSyncProject)")
        print("include-dependencies: \(cfg.includeDependencies)")
        print("include-internal:     \(cfg.includeInternal)")
    }
}

private struct ConfigInitSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "init",
        abstract: "Write ~/.config/apple-docs/config.json with defaults (including default remote instance)."
    )

    @Option(name: .long, help: "Remote apple-docs instance URL (default: https://apple-docs.everest.mt).")
    var remote = AppleDocsUserConfig.defaultPublicRemote

    @Flag(name: .long, help: "Overwrite existing config file if present.")
    var force = false

    func run() throws {
        let path = AppleDocsUserConfig.configPath()
        if FileManager.default.fileExists(atPath: path), !force {
            print("Config already exists at \(path) (pass --force to overwrite).")
            return
        }
        var cfg = AppleDocsUserConfig()
        try cfg.setValue(remote, forKey: "remote")
        try cfg.save()
        print("Wrote \(path) (remote = \(cfg.remote ?? ""))")
    }
}

private struct ConfigPathSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "path",
        abstract: "Print the resolved configuration file path."
    )

    func run() {
        print(AppleDocsUserConfig.configPath())
    }
}

private struct ConfigGetSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "get",
        abstract: "Get a single configuration key."
    )

    @Argument(help: "Configuration key name.") var key: String

    func run() throws {
        print(try AppleDocsUserConfig.load().value(forKey: key) ?? "")
    }
}

private struct ConfigSetSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Set a configuration key in ~/.config/apple-docs/config.json."
    )

    @Argument(help: "Configuration key name.") var key: String
    @Argument(help: "Configuration value.") var value: String

    func run() throws {
        var cfg = AppleDocsUserConfig.load()
        try cfg.setValue(value, forKey: key)
        try cfg.save()
        print("Set \(key) = \(try cfg.value(forKey: key) ?? "") in \(AppleDocsUserConfig.configPath())")
    }
}

private struct ConfigUnsetSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "unset",
        abstract: "Reset a configuration key back to its default value."
    )

    @Argument(help: "Configuration key name.") var key: String

    func run() throws {
        var cfg = AppleDocsUserConfig.load()
        try cfg.unset(key: key)
        try cfg.save()
        print("Reset \(key) in \(AppleDocsUserConfig.configPath())")
    }
}
