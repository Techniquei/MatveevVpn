import Foundation

@main struct AppLoggerTests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("app.log")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let secret = "vless://test-credential@vpn.example.invalid:443?security=tls#Private"
        try Data("legacy diagnostic: \(secret)\n".utf8).write(to: file)
        let logger = AppLogger(file: file)
        let upgradedLog = try String(contentsOf: file, encoding: .utf8)
        precondition(!upgradedLog.contains("test-credential"), "Old logs must be sanitized on upgrade")
        logger.write("new diagnostic: \(secret.uppercased()) HYSTERIA2://hy-secret@example.invalid HY2://alias-secret@example.invalid\nRuntime core: sing-box")
        let sanitized = logger.contents()
        precondition(!sanitized.localizedCaseInsensitiveContains("test-credential"))
        precondition(!sanitized.localizedCaseInsensitiveContains("vless://"))
        precondition(!sanitized.contains("hy-secret") && !sanitized.contains("alias-secret"))
        precondition(sanitized.contains("Runtime core: sing-box"))

        let export = logger.contents(appending: "\nRuntime diagnostics: \(secret) HY2://runtime-password@example.invalid")
        precondition(export.contains("Runtime diagnostics: [VLESS connection redacted] [Hysteria 2 connection redacted]"))
        precondition(!export.contains("test-credential") && !export.contains("runtime-password"))
        precondition(!logger.contents().contains("Runtime diagnostics:"))

        for index in 0..<80 {
            logger.write("entry-\(index) " + String(repeating: "x", count: 50_000))
            let size = try Data(contentsOf: file).count
            precondition(size <= AppLogger.maximumBytes, "Log exceeded its hard size limit")
        }
        let text = logger.contents()
        precondition(text.contains("entry-79"), "Newest log entries must be retained")
        precondition(!text.contains("entry-0 "), "Old entries must be removed")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as! NSNumber
        precondition(permissions.intValue == 0o600)
        let date = Date(timeIntervalSince1970: 1_782_637_445)
        let name = AppLogger.exportFileName(at: date, timeZone: TimeZone(secondsFromGMT: 0)!)
        precondition(name == "matveevVpn-2026-06-28_09-04-05.log", "Exported logs need a unique, sortable timestamp: \(name)")
        print("app logger: hard size limit, retention and export filename passed")
    }
}
