import Foundation
import CryptoKit

struct CommandResult { let status: Int32; let output: String }

enum Command {
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval? = nil) async -> CommandResult {
        if let timeout, timeout <= 0 { return CommandResult(status: 124, output: "Operation timed out.") }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try process.run()
                    let expiry = DispatchWorkItem {
                        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    }
                    if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: expiry) }
                    defer { expiry.cancel() }
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    continuation.resume(returning: CommandResult(status: process.terminationStatus, output: String(data: data, encoding: .utf8) ?? ""))
                } catch {
                    continuation.resume(returning: CommandResult(status: -1, output: "Could not launch a required system tool."))
                }
            }
        }
    }
}

struct SystemService {
    // Version 14 carries the operation deadline so rollback finishes before UI timeout.
    // Component 27 installs quarantined copies safely and can roll back a
    // replacement of the retired native Xray service.
    // Component 28 owns runtime retries and publishes readiness on both DNS paths.
    // Component 29 allows slow DNS replies while probing both paths concurrently.
    // Component 31 restores system DNS before retrying when both paths fail.
    // Component 33 bundles the core that verifies Hysteria 2 certificate fingerprints.
    // Component 34 installs initial rule sets for a cold start without GitHub.
    static let version = "34"
    static let operationTimeout: TimeInterval = 15
    static func checkDeadline(_ deadline: Date) throws {
        guard Date() < deadline else { throw VPNError.message("The operation exceeded its 15-second limit.") }
    }
    static let base = URL(fileURLWithPath: "/Library/Application Support/matveevVpn")
    var baseDirectory = Self.base
    var payload: URL { Bundle.main.resourceURL!.appendingPathComponent(".payload") }
    var control: URL { baseDirectory.appendingPathComponent("control") }
    var installed: Bool { FileManager.default.fileExists(atPath: baseDirectory.appendingPathComponent("bin/controller.sh").path) }
    var currentVersion: String { (try? String(contentsOf: control.appendingPathComponent("version"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "1" }
    var runtimeStatus: String {
        (try? String(contentsOf: control.appendingPathComponent("runtime-status"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "unavailable"
    }
    var isConnecting: Bool { ["starting", "recovering", "waiting for network", "waiting for direct DNS", "waiting for VPN DNS"].contains(runtimeStatus) }
    var automaticRoutingLastUpdate: Date? {
        Self.routingUpdateDate(at: control.appendingPathComponent("routing-updated-at"))
    }
    static func routingUpdateDate(at file: URL) -> Date? {
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let seconds = TimeInterval(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              seconds.isFinite, seconds > 0, seconds <= Date().timeIntervalSince1970 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
    var running: Bool {
        let file = control.appendingPathComponent("runtime-status")
        guard (try? String(contentsOf: file, encoding: .utf8))?.hasPrefix("running") == true else { return false }
        if currentVersion == "1" { return true }
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return modified.map { Date().timeIntervalSince($0) < 10 } ?? false
    }

    func send(_ action: String, until deadline: Date = Date().addingTimeInterval(Self.operationTimeout)) async throws {
        guard ["on", "off", "restart", "reload", "reset"].contains(action) else { throw VPNError.message("Invalid controller command.") }
        try Self.checkDeadline(deadline)
        let token = UUID().uuidString
        let response = control.appendingPathComponent("response-\(token)")
        let expiry = Int64(deadline.timeIntervalSince1970 * 1000)
        // Components before 14 read only action/token; a third field invalidates
        // their token. Keep Disconnect and Reset usable before the service upgrade.
        let supportsDeadline = (Int(currentVersion) ?? 1) >= 14
        let command = supportsDeadline ? "\(action) \(token) \(expiry)\n" : "\(action) \(token)\n"
        try privateWrite(Data(command.utf8), to: control.appendingPathComponent("command"))
        while Date() < deadline {
            if let value = try? String(contentsOf: response, encoding: .utf8) {
                try? FileManager.default.removeItem(at: response)
                let result = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if result == "ok" || (result == "pending" && ["on", "restart"].contains(action)) { return }
                let explanation: String
                switch action {
                case "on", "restart":
                    explanation = runtimeStatus == "waiting to retry"
                        ? "VPN could not start. The controller will retry automatically. See diagnostics for the cause."
                        : "VPN could not start. See diagnostics for the cause."
                case "reload": explanation = "Could not apply the configuration. The previous configuration was retained."
                case "off": explanation = "The controller could not confirm that the VPN stopped."
                case "reset": explanation = "The controller could not complete the reset."
                default: explanation = "The controller could not complete the operation."
                }
                throw VPNError.diagnostic(explanation, recentRuntimeErrors())
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw VPNError.diagnostic("The operation exceeded its 15-second limit.", recentRuntimeErrors())
    }

    func generate(_ state: SavedState, at stage: URL, until deadline: Date = Date().addingTimeInterval(Self.operationTimeout)) async throws -> URL {
        try Self.checkDeadline(deadline)
        let started = ProcessInfo.processInfo.systemUptime
        try state.rules.validate()
        let index: Int
        let useSingBoxReality: Bool
        if state.subscription.isEmpty && state.selectedNodeID == nil && !state.desiredOn {
            // Index zero provisions the stopped component before a subscription exists.
            index = 0
            useSingBoxReality = false
        } else {
            let nodes = try Subscription.nodes(state.subscription)
            guard let node = nodes.first(where: { $0.id == state.selectedNodeID }) else { throw VPNError.message("Choose a node before applying changes.") }
            index = node.index
            useSingBoxReality = state.preferSingBoxReality == true && node.supportsSingBoxReality
        }
        let subscription = stage.appendingPathComponent("subscription")
        let rules = stage.appendingPathComponent("rules.json")
        let config = stage.appendingPathComponent("config.json")
        try privateWrite(Data(state.subscription.utf8), to: subscription)
        try privateWrite(JSONEncoder().encode(state.rules), to: rules)
        if index > 0 && state.rules.adBlockingEnabled {
            try AdBlockRuleStore().materialize(
                in: stage,
                bundledFile: payload.appendingPathComponent("rules/hagezi-pro-mini.txt")
            )
        }
        var arguments = [payload.appendingPathComponent("tools/build-config.rb").path, subscription.path, config.path, String(index), rules.path]
        if useSingBoxReality { arguments.append("--sing-box-reality") }
        let generated = await Command.run("/usr/bin/ruby", arguments, timeout: deadline.timeIntervalSinceNow)
        try Self.checkDeadline(deadline)
        AppLogger.shared.write("configuration generation: duration_ms=\(Int((ProcessInfo.processInfo.systemUptime - started) * 1000))")
        guard generated.status == 0 else { throw VPNError.diagnostic("Could not generate the VPN configuration. Check the selected server and routing rules.", generated.output) }
        let validationStarted = ProcessInfo.processInfo.systemUptime
        defer { AppLogger.shared.write("configuration validation: duration_ms=\(Int((ProcessInfo.processInfo.systemUptime - validationStarted) * 1000))") }
        let checked = await Command.run(payload.appendingPathComponent("sing-box").path, ["check", "-c", config.path], timeout: deadline.timeIntervalSinceNow)
        try Self.checkDeadline(deadline)
        guard checked.status == 0 else { throw VPNError.diagnostic("The configuration did not pass validation. Check the node and routing expressions.", checked.output) }
        let xrayConfig = URL(fileURLWithPath: config.path + ".xray.json")
        if FileManager.default.fileExists(atPath: xrayConfig.path) {
            let xrayChecked = await Command.run(payload.appendingPathComponent("xray").path, ["run", "-test", "-c", xrayConfig.path], timeout: deadline.timeIntervalSinceNow)
            try Self.checkDeadline(deadline)
            guard xrayChecked.status == 0 else { throw VPNError.diagnostic("The Xray transport configuration did not pass validation. Check the selected node.", xrayChecked.output) }
        }
        return config
    }

    func deploy(_ config: URL, until deadline: Date = Date().addingTimeInterval(Self.operationTimeout)) async throws {
        try Self.checkDeadline(deadline)
        let pendingXray = control.appendingPathComponent("pending-xray.json")
        try? FileManager.default.removeItem(at: pendingXray)
        let xrayConfig = URL(fileURLWithPath: config.path + ".xray.json")
        if FileManager.default.fileExists(atPath: xrayConfig.path) {
            try privateWrite(Data(contentsOf: xrayConfig), to: pendingXray)
        }
        try privateWrite(Data(contentsOf: config), to: control.appendingPathComponent("pending-config.json"))
        try await send("reload", until: deadline)
    }

    func configurationMatches(_ config: URL) -> Bool {
        guard let data = try? Data(contentsOf: config),
              let active = try? String(contentsOf: control.appendingPathComponent("config-sha256"), encoding: .utf8)
        else { return false }
        let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return active.trimmingCharacters(in: .whitespacesAndNewlines) == expected
    }

    func install(_ config: URL, desiredOn: Bool) async throws {
        let script = payload.appendingPathComponent("install-service.sh")
        let command = ["/bin/bash", script.path, payload.path, config.path, String(getuid()), String(getgid()), "off"].map(Self.quote).joined(separator: " ")
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let result = await Command.run("/usr/bin/osascript", ["-e", "do shell script \"\(escaped)\" with administrator privileges"])
        guard result.status == 0 else {
            let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let details = output.isEmpty ? "osascript exited with status \(result.status)." : output
            let cancelled = output.localizedCaseInsensitiveContains("user canceled") || output.contains("(-128)")
            let summary = cancelled
                ? "System installation was cancelled. Your settings were preserved."
                : "System installation failed. Your settings were preserved. Export Logs for technical details."
            throw VPNError.diagnostic(summary, details)
        }
        for _ in 0..<150 {
            if currentVersion == Self.version && runtimeStatus == "stopped" {
                if desiredOn { try await send("on", until: Date().addingTimeInterval(Self.operationTimeout)) }
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw VPNError.diagnostic("The service was installed but did not become ready within 15 seconds.", recentRuntimeErrors())
    }

    func recentRuntimeErrors() -> String {
        recentRuntimeErrorDetails() ?? "The VPN runtime did not provide an error log."
    }

    var connectionDiagnostics: String? {
        let sources = [("Latest DNS check", "last-dns-check"), ("Recent connection events", "connection-events")]
        let sections = sources.compactMap { title, name -> String? in
            guard let text = try? String(contentsOf: control.appendingPathComponent(name), encoding: .utf8) else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : "\(title)\n\(trimmed)"
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }

    func recentRuntimeErrorDetails() -> String? {
        let files = [control.appendingPathComponent("last-error.log"), baseDirectory.appendingPathComponent("run/vpn.error.log")]
        let details = files.compactMap { file -> String? in
            if let text = try? String(contentsOf: file, encoding: .utf8), !text.isEmpty {
                return file.lastPathComponent + ":\n" + text.split(separator: "\n").suffix(80).joined(separator: "\n")
            }
            return nil
        }
        return details.isEmpty ? nil : details.joined(separator: "\n\n")
    }

    static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

func privateWrite(_ data: Data, to file: URL) throws {
    try data.write(to: file, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
}

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("matveev-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return url
}
