import SwiftUI

// Appended to the real UI source with fake config, command and subscription boundaries.
@main struct InteractionPreview: App {
    @StateObject private var controller: VPNController

    init() {
        SystemService.installedValue = true
        let root = try! temporaryDirectory()
        let store = StateStore(directory: root, legacyDirectory: root.appendingPathComponent("none"), runtimeHashFile: root.appendingPathComponent("none"))
        if ProcessInfo.processInfo.arguments.contains("--subscriptions") {
            func servers(_ names: [String]) -> String {
                names.enumerated().map { index, name in
                    let host = name == "Zürich" ? "zurich" : name.lowercased()
                    let label = name.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? name
                    return "vless://11111111-1111-1111-1111-111111111111@\(host).example.invalid:\(443 + index)?security=tls#\(label)"
                }.joined(separator: "\n")
            }
            let home = servers(["Frankfurt", "Amsterdam", "Helsinki"])
            let travel = servers(["Vienna", "Zürich"])
            var state = SavedState()
            state.subscription = home
            state.subscriptionName = "Home"
            state.selectedNodeID = try! Subscription.nodes(home).first?.id
            state.otherSubscriptions = [
                SavedSubscription(id: UUID(), name: "Travel", url: "", content: travel, selectedNodeID: nil,
                                  lastRefresh: nil, happCompatibility: false)
            ]
            try! store.save(state)
            SubscriptionFetcher.response = Data(servers(["Prague", "Paris"]).utf8)
            Command.directInterfaceAvailable = true
            Command.pingDelay = 0.45
        }
        _controller = StateObject(wrappedValue: VPNController(store: store))
    }

    var body: some Scene {
        Window("Main — fake service", id: "main") {
            MainView(controller: controller, speedMonitor: SpeedMonitor()).toolbar { PreviewNavigation() }
        }.windowResizability(.contentSize)
        Window("Subscription — fake service", id: "connection") {
            ConnectionView(controller: controller).toolbar { PreviewNavigation() }
        }.windowResizability(.contentSize)
        Window("Settings — fake service", id: "settings") {
            SettingsView(controller: controller).toolbar { PreviewNavigation() }
        }.windowResizability(.contentSize)
        Window("Routing — fake service", id: "routing") {
            RoutingRulesView(controller: controller).toolbar { PreviewNavigation() }
        }.windowResizability(.contentSize)
    }
}

private struct PreviewNavigation: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Menu("Preview") {
            Button("Subscription") { openWindow(id: "connection") }
            Button("Settings") { openWindow(id: "settings") }
            Button("Routing") { openWindow(id: "routing") }
            Button("Main") { openWindow(id: "main") }
        }
    }
}
