import AppleDocsCommands
import ArgumentParser
import Foundation

/// `apple-docs config` subcommand group (`show`, `get`, `set`, `unset`).
struct ConfigSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Inspect or update user configuration (~/.apple-docs/config.json).",
        subcommands: [
            ConfigShowSubcommand.self,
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
            let data = try encoder.encode(cfg)
            print(String(decoding: data, as: UTF8.self))
            return
        }
        print("config:         \(AppleDocsUserConfig.configPath())")
        print("remote:         \(cfg.remote ?? "(not set)")")
        print("offline:        \(cfg.offline)")
        print("remote-timeout: \(cfg.remoteTimeoutSeconds)s")
        print("local-boost:    \(cfg.localBoost)")
    }
}

private struct ConfigGetSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "get",
        abstract: "Get a single configuration key (remote, offline, remote-timeout, local-boost)."
    )

    @Argument(help: "Configuration key name.") var key: String

    func run() throws {
        let cfg = AppleDocsUserConfig.load()
        let value = try cfg.value(forKey: key)
        print(value ?? "")
    }
}

private struct ConfigSetSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Set a configuration key (e.g. `apple-docs config set remote https://apple-docs.everest.mt`)."
    )

    @Argument(help: "Configuration key name.") var key: String
    @Argument(help: "Configuration value.") var value: String

    func run() throws {
        var cfg = AppleDocsUserConfig.load()
        try cfg.setValue(value, forKey: key)
        try cfg.save()
        print("Set \(key) = \(try cfg.value(forKey: key) ?? "")")
    }
}

private struct ConfigUnsetSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "unset",
        abstract: "Reset a configuration key to its default value."
    )

    @Argument(help: "Configuration key name.") var key: String

    func run() throws {
        var cfg = AppleDocsUserConfig.load()
        try cfg.unset(key: key)
        try cfg.save()
        print("Reset \(key)")
    }
}
