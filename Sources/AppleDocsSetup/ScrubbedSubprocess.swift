import Foundation
import Subprocess

#if canImport(System)
    import System
#elseif canImport(SystemPackage)
    import SystemPackage
#endif

/// Hardened subprocess runner backed by `swiftlang/swift-subprocess` (Threat Model T-05).
///
/// Enforces:
/// - Argv-only execution (zero shell interpolation).
/// - Scrubbed environment allowlist (`PATH`, `HOME`, `TMPDIR`, `LANG`, `LC_ALL` only) so operator
///   credentials like `GITHUB_TOKEN` never leak into helper tools (`tar`, `zstd`, `hdiutil`, `pkgutil`).
/// - Bounded stdout/stderr collection caps.
public enum ScrubbedSubprocess: Sendable {
    /// Result returned by a completed subprocess invocation.
    public struct Outcome: Hashable, Sendable {
        public let exitCode: Int32
        public let stdout: String
        public let stderr: String
    }

    /// Standard environment keys permitted to pass into child setup processes.
    public static let defaultAllowedEnvKeys: Set<String> = ["PATH", "HOME", "TMPDIR", "LANG", "LC_ALL"]

    /// Builds a scrubbed environment dictionary retaining only `allowedKeys`.
    public static func scrubbedEnvironment(
        from source: [String: String]? = nil,
        allowedKeys: Set<String> = defaultAllowedEnvKeys
    ) -> [String: String] {
        let env = source ?? ProcessInfo.processInfo.environment
        var filtered: [String: String] = [:]
        for key in allowedKeys {
            if let value = env[key] {
                filtered[key] = value
            }
        }
        if filtered["PATH"] == nil {
            filtered["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        }
        return filtered
    }

    /// Executes `executable` requiring exit status `0`, returning standard output or throwing
    /// ``SetupError/commandFailed(tool:exitCode:stderr:)``.
    public static func runChecked(
        executable: String,
        arguments: [String],
        toolLabel: String? = nil,
        maxOutputBytes: Int = 1_048_576,
        additionalEnv: [String: String] = [:],
        timeout: Duration? = nil
    ) async throws(SetupError) -> String {
        let outcome = try await ScrubbedSubprocess.run(
            executable: executable,
            arguments: arguments,
            maxOutputBytes: maxOutputBytes,
            additionalEnv: additionalEnv,
            timeout: timeout
        )
        guard outcome.exitCode == 0 else {
            throw .commandFailed(tool: toolLabel ?? executable, exitCode: outcome.exitCode, stderr: outcome.stderr)
        }
        return outcome.stdout
    }

    /// Executes `executable` (by name via `PATH` or absolute path) with scrubbed environment,
    /// optional deadline, and capped output.
    public static func run(
        executable: String,
        arguments: [String],
        maxOutputBytes: Int = 1_048_576,
        additionalEnv: [String: String] = [:],
        timeout: Duration? = nil
    ) async throws(SetupError) -> Outcome {
        var envMap = scrubbedEnvironment()
        for (key, value) in additionalEnv {
            envMap[key] = value
        }
        var rawEnv: [Environment.Key: String] = [:]
        for (key, value) in envMap {
            if let envKey = Environment.Key(rawValue: key) {
                rawEnv[envKey] = value
            }
        }
        let exec: Executable = executable.hasPrefix("/") ? .path(FilePath(executable)) : .name(executable)
        let customEnv: Environment = .custom(rawEnv)
        do {
            let outcome: Outcome
            if let timeout {
                outcome = try await withThrowingTaskGroup(of: Outcome.self) { group in
                    group.addTask {
                        try await Self.executeSubprocess(
                            exec: exec,
                            arguments: arguments,
                            environment: customEnv,
                            maxOutputBytes: maxOutputBytes
                        )
                    }
                    group.addTask {
                        try await Task.sleep(for: timeout)
                        throw SetupError.ioFailure(
                            "Subprocess '\(executable)' timed out after \(timeout)."
                        )
                    }
                    guard let first = try await group.next() else {
                        throw SetupError.ioFailure("Subprocess '\(executable)' produced no result.")
                    }
                    group.cancelAll()
                    return first
                }
            } else {
                outcome = try await Self.executeSubprocess(
                    exec: exec,
                    arguments: arguments,
                    environment: customEnv,
                    maxOutputBytes: maxOutputBytes
                )
            }
            return outcome
        } catch let error as SetupError {
            throw error
        } catch {
            throw .ioFailure("Subprocess '\(executable)' failed to launch: \(error)")
        }
    }

    private static func executeSubprocess(
        exec: Executable,
        arguments: [String],
        environment: Environment,
        maxOutputBytes: Int
    ) async throws -> Outcome {
        let result = try await Subprocess.run(
            exec,
            arguments: Arguments(arguments),
            environment: environment,
            output: .string(limit: maxOutputBytes),
            error: .string(limit: maxOutputBytes)
        )
        let code: Int32 =
            switch result.terminationStatus {
                case .exited(let status): status
                case .signaled(let signal): -signal
            }
        return Outcome(
            exitCode: code,
            stdout: result.standardOutput,
            stderr: result.standardError
        )
    }
}
