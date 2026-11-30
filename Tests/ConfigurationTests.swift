import Foundation

@main struct ConfigurationTests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("VPN")
        let service = legacy.appendingPathComponent(".service")
        try FileManager.default.createDirectory(at: service.appendingPathComponent("private"), withIntermediateDirectories: true)
        let a = "vless://11111111-1111-1111-1111-111111111111@example.com:443?security=tls&type=tcp#First"
        let b = "vless://22222222-2222-2222-2222-222222222222@second.example.com:443?type=tcp&security=tls#Second"
        let text = a + "\n" + b + "\n"
        let nodes = try Subscription.nodes(text)
        let reordered = try Subscription.nodes(b + "\n" + a)
        precondition(nodes[0].id == reordered[1].id)
        let renamed = try Subscription.nodes(a.replacingOccurrences(of: "#First", with: "#Renamed").replacingOccurrences(of: "security=tls&type=tcp", with: "type=tcp&security=tls"))
        precondition(nodes[0].id == renamed[0].id)
        let decoded = try Subscription.decode(Data(Data(text.utf8).base64EncodedString().utf8))
        precondition(decoded == text)
        let urlSafe = Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let decodedURLSafe = try Subscription.decode(Data(urlSafe.utf8))
        precondition(decodedURLSafe == text)
        let mixed = "\u{feff}vmess://unsupported\n" + text + "trojan://unsupported\n"
        let decodedMixed = try Subscription.decode(Data(mixed.utf8))
        precondition(decodedMixed == text)
        let decodedDirect = try Subscription.decode(Data(a.utf8))
        precondition(decodedDirect == a + "\n")
        let pin = String(repeating: "ab", count: 32)
        let hy2 = "hysteria2://test%3Apass@192.0.2.1:27017?pinSHA256=\(pin)&sni=192.0.2.1#🇨🇦 Канада"
        let mixedHysteria = "trojan://unsupported\r\n" + a + "\r\n" + hy2
        let hy2Encoded = Data(mixedHysteria.utf8).base64EncodedString()
        let decodedHy2 = try Subscription.decode(Data(hy2Encoded.utf8))
        let hy2Nodes = try Subscription.nodes(decodedHy2)
        precondition(hy2Nodes.map(\.vpnProtocol) == [.vless, .hysteria2])
        precondition(hy2Nodes[1].name == "🇨🇦 Канада" && hy2Nodes[1].port == 27017 && hy2Nodes[1].index == 2)
        precondition(hy2Nodes[0].id == nodes[0].id && !hy2Nodes[1].supportsSingBoxReality)
        let equivalentHy2 = "HY2://test%3Apass@192.0.2.1:27017/?sni=192.0.2.1&pinSHA256=\(pin)#Renamed"
        let equivalentNodes = try Subscription.nodes(equivalentHy2)
        precondition(equivalentNodes.first?.id == hy2Nodes[1].id)
        let defaultPort = try Subscription.nodes("hy2://password@[2001:db8::1]")
        precondition(defaultPort.first?.port == 443 && defaultPort.first?.host == "2001:db8::1")
        for invalid in ["hy2://example.com:443", "hy2://password@example.com:0", "hy2://password@example.com?pinSHA256="] {
            do { _ = try Subscription.decode(Data(invalid.utf8)); fatalError("Invalid Hysteria 2 URI accepted") } catch {}
        }
        let happHy2 = """
        {"remarks":"Happ Hysteria 2","outbounds":[{"protocol":"hysteria","settings":{"version":2,"address":"happ.example.com","port":27017},"streamSettings":{"network":"hysteria","security":"tls","hysteriaSettings":{"version":2,"auth":"user:pass"},"tlsSettings":{"serverName":"cover.example.com","pinnedPeerCertSha256":"\(pin)"}}}]}
        """
        let happHy2Link = try Subscription.decode(Data(happHy2.utf8), allowHappJSON: true)
        let happHy2Parts = URLComponents(string: happHy2Link.trimmingCharacters(in: .newlines))
        precondition(happHy2Parts?.scheme == "hysteria2" && happHy2Parts?.user == "user:pass")
        precondition(happHy2Parts?.percentEncodedUser == "user%3Apass" && happHy2Parts?.password == nil)
        precondition(happHy2Parts?.queryItems?.first(where: { $0.name == "pinSHA256" })?.value == pin)
        let happJSON = """
        [{"remarks":"Happ Test","outbounds":[{"tag":"proxy","protocol":"vless","settings":{"vnext":[{"address":"happ.example.com","port":443,"users":[{"id":"33333333-3333-3333-3333-333333333333","encryption":"none","flow":"xtls-rprx-vision"}]}]},"streamSettings":{"network":"tcp","security":"reality","realitySettings":{"serverName":"cover.example.com","fingerprint":"chrome","publicKey":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","shortId":"0123456789abcdef","spiderX":"/"}}},{"tag":"direct","protocol":"freedom"}]}]
        """
        let decodedHapp = try Subscription.decode(Data(happJSON.utf8), allowHappJSON: true)
        let happComponents = URLComponents(string: decodedHapp.trimmingCharacters(in: .whitespacesAndNewlines))!
        let happQuery = Dictionary(uniqueKeysWithValues: happComponents.queryItems!.map { ($0.name, $0.value ?? "") })
        let happNodes = try Subscription.nodes(decodedHapp)
        precondition(happNodes.first?.supportsSingBoxReality == true)
        for incompatible in [
            decodedHapp.replacingOccurrences(of: "type=tcp", with: "type=xhttp"),
            decodedHapp.replacingOccurrences(of: "#", with: "&pqv=verification#"),
            decodedHapp.replacingOccurrences(of: "encryption=none", with: "encryption=custom")
        ] {
            let parsed = try Subscription.nodes(incompatible)
            precondition(parsed.first?.supportsSingBoxReality == false)
        }
        precondition(happComponents.host == "happ.example.com" && happComponents.port == 443)
        precondition(happComponents.fragment == "Happ Test")
        precondition(happQuery["type"] == "tcp" && happQuery["security"] == "reality")
        precondition(happQuery["pbk"] == "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" && happQuery["sid"] == "0123456789abcdef")
        do { _ = try Subscription.decode(Data("garbage".utf8)); fatalError("Invalid subscription accepted") } catch {}
        try Data(text.utf8).write(to: service.appendingPathComponent("private/subscription.decoded"))
        try Data("2\n".utf8).write(to: service.appendingPathComponent("current-server.txt"))
        try Data("https://example.com/private-token\n".utf8).write(to: service.appendingPathComponent("private/subscription-url.txt"))
        try Data("{\"domains\":[\"example.com\"],\"applications\":[\"Example\"],\"processPathRegexes\":[\"[\"]}".utf8).write(to: legacy.appendingPathComponent("routing-rules.json"))
        let hashFile = root.appendingPathComponent("runtime-hash")
        let store = StateStore(directory: root.appendingPathComponent("settings"), legacyDirectory: legacy, runtimeHashFile: hashFile)
        var state = try store.load()
        precondition(state.migratedFromV1 && state.selectedNodeID == nodes[1].id)
        precondition(state.rules.domains == ["example.com"], "Legacy domains must survive removal of application rules")
        try state.rules.validate()
        let encodedRules = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state.rules)) as! [String: Any]
        precondition(encodedRules["applications"] == nil && encodedRules["processPathRegexes"] == nil,
                     "Removed application rules must not be saved again")
        precondition(state.rules.automaticRoutingEnabled && state.rules.automaticServices == AutomaticRoutingCatalog.recommended)
        precondition(!state.rules.adBlockingEnabled)
        state.rules.mode = .all
        try store.save(state)
        let saved = try store.load()
        precondition(saved.rules.mode == .all)
        let permissions = try FileManager.default.attributesOfItem(atPath: store.file.path)[.posixPermissions] as! NSNumber
        precondition(permissions.intValue == 0o600)
        var next = state; next.rules.domains = ["*.new.example.com"]
        try next.rules.validate()
        try store.stage(next, config: Data("new config".utf8))
        let pending = try JSONDecoder().decode(StateStore.Pending.self, from: Data(contentsOf: store.pendingFile))
        try Data(pending.configHash.utf8).write(to: hashFile)
        let recovered = try store.load()
        precondition(recovered.rules.domains == next.rules.domains, "Applied transaction must recover after app interruption")
        try store.stage(state, config: Data("rejected config".utf8))
        let unchanged = try store.load()
        precondition(unchanged.rules.domains == next.rules.domains, "Rejected transaction must not replace settings")
        var invalid = RoutingRules(); invalid.domains = ["https://example.com"]
        do { try invalid.validate(); fatalError("URL accepted as domain") } catch {}
        var invalidPreset = RoutingRules(); invalidPreset.automaticServices = ["not-a-real-preset"]
        do { try invalidPreset.validate(); fatalError("Unknown service preset accepted") } catch {}
        try store.save(try store.freshState())
        let reset = try store.load()
        precondition(reset.subscription.isEmpty, "Reset must not remigrate legacy settings")
        precondition(reset.rules.domains.isEmpty, "Reset must clear custom domains")
        precondition(reset.rules.automaticRoutingEnabled && reset.rules.automaticServices == AutomaticRoutingCatalog.recommended, "Reset must enable every service preset")
        precondition(!reset.rules.adBlockingEnabled, "Ad blocking must remain opt-in")

        let freshStore = StateStore(directory: root.appendingPathComponent("fresh-settings"), legacyDirectory: root.appendingPathComponent("missing-legacy"), runtimeHashFile: hashFile)
        let fresh = try freshStore.load()
        precondition(fresh.rules == reset.rules, "Fresh installs must use service presets without hidden custom rules")
        var customized = fresh
        customized.rules.domains = ["custom.example.com"]
        try freshStore.save(customized)
        let preserved = try freshStore.load()
        precondition(preserved.rules.domains == ["custom.example.com"], "Updates must not replace saved user rules")

        let incompleteLegacy = root.appendingPathComponent("incomplete-legacy")
        let incompleteService = incompleteLegacy.appendingPathComponent(".service")
        try FileManager.default.createDirectory(at: incompleteService.appendingPathComponent("private"), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: incompleteService.appendingPathComponent("private/subscription.decoded"))
        try Data("1\n".utf8).write(to: incompleteService.appendingPathComponent("current-server.txt"))
        let incompleteStore = StateStore(directory: root.appendingPathComponent("incomplete-settings"), legacyDirectory: incompleteLegacy, runtimeHashFile: hashFile)
        let recoveredLegacy = try incompleteStore.load()
        precondition(recoveredLegacy.selectedNodeID == nodes[0].id, "Incomplete legacy subscription must still migrate")
        precondition(recoveredLegacy.rules == fresh.rules, "Missing legacy routing rules must fall back to service presets")
        print("configuration: presets, migration, persistence, transaction recovery, reset, node identity and decoding passed")
    }
}
