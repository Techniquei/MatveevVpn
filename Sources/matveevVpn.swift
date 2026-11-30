import SwiftUI
import AppKit
import Darwin

@MainActor
final class SpeedMonitor: ObservableObject {
    @Published var downloadSpeed: Double = 0
    @Published var uploadSpeed: Double = 0

    private var previous: (received: UInt64, sent: UInt64, time: Date)?
    private var timer: Timer?

    init() {
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let monitor = self else { return }
            Task { @MainActor in monitor.sample() }
        }
    }

    private func sample() {
        let now = Date()
        guard let totals = Self.tunnelTotals() else {
            previous = nil
            updateSpeeds(download: 0, upload: 0)
            return
        }

        guard let old = previous else {
            previous = (totals.received, totals.sent, now)
            updateSpeeds(download: 0, upload: 0)
            return
        }
        let elapsed = max(now.timeIntervalSince(old.time), 0.1)
        let receivedDelta = totals.received >= old.received ? totals.received - old.received : 0
        let sentDelta = totals.sent >= old.sent ? totals.sent - old.sent : 0
        previous = (totals.received, totals.sent, now)
        updateSpeeds(download: Double(receivedDelta) / elapsed, upload: Double(sentDelta) / elapsed)
    }

    private func updateSpeeds(download: Double, upload: Double) {
        downloadSpeed = download
        uploadSpeed = upload
    }

    private nonisolated static func tunnelTotals() -> (received: UInt64, sent: UInt64)? {
        var firstAddress: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&firstAddress) == 0, let firstAddress else { return nil }
        defer { freeifaddrs(firstAddress) }

        var tunnelName: String?
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddress
        while let current = cursor {
            let interface = current.pointee
            if let address = interface.ifa_addr,
               address.pointee.sa_family == UInt8(AF_INET) {
                var ipv4 = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &ipv4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil,
                   String(cString: buffer) == "198.18.0.1" {
                    tunnelName = String(cString: interface.ifa_name)
                    break
                }
            }
            cursor = interface.ifa_next
        }

        guard let tunnelName else { return nil }
        cursor = firstAddress
        while let current = cursor {
            let interface = current.pointee
            if String(cString: interface.ifa_name) == tunnelName,
               let dataPointer = interface.ifa_data {
                let data = dataPointer.assumingMemoryBound(to: if_data.self).pointee
                return (UInt64(data.ifi_ibytes), UInt64(data.ifi_obytes))
            }
            cursor = interface.ifa_next
        }
        return nil
    }
}

enum AppPalette {
    static let cyan = Color(red: 0.25, green: 0.80, blue: 0.94)
    static let blue = Color(red: 0.32, green: 0.48, blue: 0.95)
    static let violet = Color(red: 0.64, green: 0.55, blue: 0.94)
    static let background = LinearGradient(
        colors: [Color(red: 0.035, green: 0.065, blue: 0.13), Color(red: 0.065, green: 0.055, blue: 0.15)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
}

private struct ActionIconButton: View {
    let systemName: String
    let title: String
    var active = false
    var loading = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Group {
                if loading { ProgressView().controlSize(.small).tint(.white) }
                else { Image(systemName: systemName).font(.system(size: 19, weight: .semibold)) }
            }
            .frame(width: 48, height: 48)
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEnabled ? Color.white : Color.secondary)
        .background {
            RoundedRectangle(cornerRadius: 14)
                .fill(active ? AppPalette.blue.opacity(hovering && isEnabled ? 0.95 : 0.75) : Color.white.opacity(hovering && isEnabled ? 0.14 : 0.07))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(hovering && isEnabled ? 0.22 : 0), lineWidth: 1)
        }
        .opacity(isEnabled ? 1 : 0.42)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

private struct TrafficSummaryView: View {
    @ObservedObject var monitor: SpeedMonitor
    @ObservedObject var controller: VPNController

    var body: some View {
        HStack(spacing: 20) {
            speedMetric(monitor.downloadSpeed, title: "Download", icon: "arrow.down", activeColor: AppPalette.cyan)
            speedMetric(monitor.uploadSpeed, title: "Upload", icon: "arrow.up", activeColor: AppPalette.violet)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
        .overlay(alignment: .top) { Divider() }
    }

    private func speedText(_ value: Double) -> String {
        if value < 1 { return "0 B/s" }
        if value < 1024 { return String(format: "%.0f B/s", value) }
        if value < 1_048_576 { return String(format: "%.1f KB/s", value / 1024) }
        if value < 1_073_741_824 { return String(format: "%.1f MB/s", value / 1_048_576) }
        return String(format: "%.1f GB/s", value / 1_073_741_824)
    }

    private func speedMetric(_ value: Double, title: String, icon: String, activeColor: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .foregroundStyle(activeColor)
            Text(title)
                .foregroundStyle(.secondary)
            Text(speedText(value))
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(controller.hasVPNConnection ? Color.primary : Color.secondary)
        }
        .font(.caption)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(speedText(value))
    }
}

private struct RoutingRulesView: View {
    @ObservedObject var controller: VPNController
    @Environment(\.dismiss) private var dismiss
    @State private var automaticRoutingEnabled = true
    @State private var automaticServices = Set<String>()
    @State private var adBlockingEnabled = false
    @State private var domainsText = ""
    @State private var confirmClear = false
    private let presetColumns = [GridItem(.adaptive(minimum: 145), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AppWindowHeader(title: "Routing", subtitle: "Choose what uses the VPN", icon: "arrow.triangle.branch")

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Automatically route selected services", isOn: $automaticRoutingEnabled)
                            .font(.headline)
                            .modifier(InteractiveHover())
                        Text("Presets route selected services through the VPN. Lists refresh daily.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if let date = controller.automaticRoutingLastUpdate {
                            Label("Last data refresh: \(date.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock")
                                .font(.caption).foregroundStyle(AppPalette.cyan)
                        } else {
                            Text("Data update date is not available yet.").font(.caption).foregroundStyle(.secondary)
                        }

                        LazyVGrid(columns: presetColumns, alignment: .leading, spacing: 9) {
                            ForEach(AutomaticRoutingCatalog.services, id: \.self) { service in
                                Toggle(AutomaticRoutingCatalog.title(for: service), isOn: presetBinding(service))
                                    .toggleStyle(.checkbox)
                                    .modifier(InteractiveHover())
                            }
                        }
                        .disabled(!automaticRoutingEnabled)
                        .opacity(automaticRoutingEnabled ? 1 : 0.55)

                        HStack {
                            Text("Selected: \(automaticServices.count) of \(AutomaticRoutingCatalog.services.count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Select All") { automaticServices = Set(AutomaticRoutingCatalog.services) }
                                .disabled(!automaticRoutingEnabled || automaticServices.count == AutomaticRoutingCatalog.services.count)
                            Button("Clear Presets") { automaticServices.removeAll() }
                                .disabled(!automaticRoutingEnabled || automaticServices.isEmpty)
                        }
                        .controlSize(.small)

                        Divider()
                        Toggle("Block ads and trackers", isOn: $adBlockingEnabled)
                            .font(.headline)
                            .modifier(InteractiveHover())
                        Text("Blocks known third-party advertising and tracking domains. Ads delivered from the same domain as a video may still appear.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .toggleStyle(.checkbox)
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Custom rules").font(.headline)
                        Text("One domain per line. Matching sites and their subdomains use the VPN.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    domainEditor
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            Divider()

            HStack {
                Text(controller.rulesMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                Button("Revert Changes") { load(controller.state.rules) }
                Button("Clear Custom…") { confirmClear = true }
                Button("Save and Apply") {
                    controller.applyRoutingRules(
                        automaticRoutingEnabled: automaticRoutingEnabled,
                        automaticServices: automaticServices,
                        adBlockingEnabled: adBlockingEnabled,
                        domains: domainsText.components(separatedBy: .newlines)
                    )
                }
                .buttonStyle(HoverButtonStyle(prominent: true))
                .disabled(controller.isBusy || controller.needsUpgrade)
            }
        }
        .controlSize(.large)
        .tint(AppPalette.blue)
        .padding(22)
        .frame(width: 640, height: 700)
        .background(AppPalette.background)
        .preferredColorScheme(.dark)
        .buttonStyle(HoverButtonStyle())
        .confirmationDialog("Clear custom routing rules?", isPresented: $confirmClear) {
            Button("Clear Custom Rules", role: .destructive) { domainsText = "" }
        } message: { Text("Changes take effect after Save and Apply.") }
        .onAppear {
            controller.rulesMessage = ""
            controller.loadAutomaticRoutingUpdate()
            load(controller.state.rules)
        }
    }

    private var domainEditor: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Domains").font(.headline)
            Text("For example: example.com or *.example.com").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $domainsText)
                .accessibilityLabel("Custom domains")
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                .frame(height: 145)
                .modifier(InteractiveHover())
        }
        .frame(maxWidth: .infinity)
    }

    private func presetBinding(_ service: String) -> Binding<Bool> {
        Binding(
            get: { automaticServices.contains(service) },
            set: { selected in
                if selected { automaticServices.insert(service) }
                else { automaticServices.remove(service) }
            }
        )
    }

    private func load(_ rules: RoutingRules) {
        automaticRoutingEnabled = rules.automaticRoutingEnabled
        automaticServices = Set(rules.automaticServices)
        adBlockingEnabled = rules.adBlockingEnabled
        domainsText = rules.domains.joined(separator: "\n")
    }
}

private struct NodeListView: View {
    private enum ScrollAnchor { case top }

    @ObservedObject var controller: VPNController
    @Environment(\.openWindow) private var openWindow
    @State private var expandedSubscriptionIDs: Set<UUID> = []
    @State private var subscriptionToRemove: SavedSubscription?
    @State private var confirmingRemoval = false

    private var subscriptionActionsDisabled: Bool {
        controller.isBusy || controller.needsUpgrade || controller.showConnection
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let profiles = controller.savedSubscriptions
            listHeader(profiles)
            if let active = controller.activeSubscription {
                if profiles.count > 1 {
                    subscriptionList(profiles, activeID: active.id)
                } else {
                    SubscriptionRefreshStatus(controller: controller, profileID: active.id)
                        .controlSize(.small)
                    singleSubscriptionServers
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "network").font(.title).foregroundStyle(.secondary)
                    Text("Add your subscription to see servers.")
                        .font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Add subscription") {
                        openSetup()
                    }
                    .buttonStyle(HoverButtonStyle(prominent: true))
                    .disabled(subscriptionActionsDisabled)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: 320)
        .onAppear {
            if controller.savedSubscriptions.count > 1, let id = controller.activeSubscription?.id {
                expandedSubscriptionIDs.insert(id)
            }
            controller.testNodes()
        }
        .onChange(of: controller.savedSubscriptions.map(\.id)) { ids in
            expandedSubscriptionIDs.formIntersection(ids)
        }
        .onChange(of: controller.activeSubscription?.id) { id in
            if controller.savedSubscriptions.count > 1, let id {
                expandedSubscriptionIDs.insert(id)
            }
        }
        .alert("Remove subscription?", isPresented: $confirmingRemoval, presenting: subscriptionToRemove) { profile in
            Button("Remove", role: .destructive) { controller.removeSubscription(profile.id) }
            Button("Cancel", role: .cancel) {}
        } message: { profile in
            if profile.id != controller.activeSubscription?.id {
                Text("Remove \(profile.displayName) and its saved servers from this Mac?")
            } else if let replacement = controller.state.otherSubscriptions?.last {
                Text("Remove \(profile.displayName) and switch to \(replacement.displayName)?")
            } else {
                Text("Remove \(profile.displayName) and disconnect the VPN?")
            }
        }
    }

    private func listHeader(_ profiles: [SavedSubscription]) -> some View {
        HStack(spacing: 8) {
            Text(profiles.count > 1 ? "Subscriptions" : "Servers").font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if let progress = controller.allNodeTestProgress {
                Text("\(progress.completed) / \(progress.total)")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 6)
                    .frame(minWidth: 28, minHeight: 28)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("\(progress.completed) of \(progress.total) servers checked")
            } else if !profiles.isEmpty {
                listAction("Ping all servers", icon: "stopwatch") {
                    expandedSubscriptionIDs = Set(profiles.map(\.id))
                    controller.testAllNodes()
                }
            }
            if let profile = profiles.first {
                listAction("Add subscription", icon: "plus") { openSetup(adding: true) }
                    .disabled(subscriptionActionsDisabled)
                if profiles.count == 1 {
                    subscriptionMenu(profile, inHeader: true)
                }
            }
        }
        .frame(minHeight: 28)
    }

    private func listAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(InteractiveHover())
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .help(title)
        .accessibilityLabel(title)
    }

    @ViewBuilder
    private var singleSubscriptionServers: some View {
        let otherNodes = controller.unselectedNodes
        if let selected = controller.selectedNode {
            nodeButton(selected, subscriptionID: nil, selected: true)
            Divider()
        }
        if otherNodes.isEmpty {
            Text(controller.availableNodes.isEmpty ? "No servers in this subscription." : "No other servers in this subscription.")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(otherNodes) { node in
                        nodeButton(node, subscriptionID: nil, selected: false)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)
        }
    }

    private func subscriptionList(_ profiles: [SavedSubscription], activeID: UUID) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).id(ScrollAnchor.top).accessibilityHidden(true)
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(profiles) { profile in
                            subscriptionGroup(profile, isActive: profile.id == activeID)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            // Unlike .hidden, .never removes the scroller gutter with a mouse attached.
            .scrollIndicators(.never)
            .onChange(of: activeID) { _ in scroll.scrollTo(ScrollAnchor.top, anchor: .top) }
            .onChange(of: controller.state.selectedNodeID) { _ in scroll.scrollTo(ScrollAnchor.top, anchor: .top) }
        }
    }

    private func subscriptionGroup(_ profile: SavedSubscription, isActive: Bool) -> some View {
        let expanded = expandedSubscriptionIDs.contains(profile.id)
        return LazyVStack(alignment: .leading, spacing: 0) {
            subscriptionRow(profile, isActive: isActive, expanded: expanded)
            if expanded {
                SubscriptionRefreshStatus(controller: controller, profileID: profile.id)
                    .controlSize(.small)
                    .padding(.horizontal, 12)
                savedServerRows(profile, isActive: isActive)
            }
        }
        .background(.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func savedServerRows(_ profile: SavedSubscription, isActive: Bool) -> some View {
        let nodes = isActive ? controller.availableNodes : ((try? Subscription.nodes(profile.content)) ?? [])
        let selected = nodes.first { $0.id == profile.selectedNodeID }
        let ordered = (selected.map { [$0] } ?? []) + nodes.filter { $0.id != profile.selectedNodeID }
        ForEach(ordered) { node in
            Divider()
            nodeButton(node, subscriptionID: profile.id, selected: isActive && node.id == profile.selectedNodeID)
        }
        if nodes.isEmpty {
            Text("No servers in this subscription.").font(.callout).foregroundStyle(.secondary)
                .padding(12)
        }
    }

    private func subscriptionRow(_ profile: SavedSubscription, isActive: Bool, expanded: Bool) -> some View {
        let serverName = isActive ? controller.selectedNode?.name : nil
        return HStack(spacing: 4) {
            Button {
                if expanded { expandedSubscriptionIDs.remove(profile.id) }
                else { expandedSubscriptionIDs.insert(profile.id) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .frame(width: 10)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.displayName).font(.callout.weight(.semibold)).lineLimit(1)
                        if let serverName, !expanded {
                            Text(serverName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(AppPalette.cyan)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(InteractiveHover())
            .accessibilityLabel(profile.displayName)
            .accessibilityValue([isActive ? "Active subscription" : nil, expanded ? "Expanded" : "Collapsed", expanded ? nil : serverName]
                .compactMap { $0 }.joined(separator: ", "))
            .help(profile.displayName)
            subscriptionMenu(profile)
        }
        .padding(.trailing, 4)
        .background(isActive ? AppPalette.cyan.opacity(0.08) : .clear)
    }

    private func subscriptionMenu(_ profile: SavedSubscription, inHeader: Bool = false) -> some View {
        let title = "Manage \(profile.displayName)"
        return Menu {
            Button("Remove", role: .destructive) {
                subscriptionToRemove = profile
                confirmingRemoval = true
            }
        } label: {
            Label(title, systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .controlSize(.small)
        .fixedSize()
        .modifier(InteractiveHover())
        .background(.white.opacity(inHeader ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8))
        .help(title)
        .accessibilityLabel(title)
        .disabled(subscriptionActionsDisabled)
    }

    private func openSetup(adding: Bool = false) {
        controller.openSetup(adding: adding)
        openWindow(id: "connection")
    }

    private func nodeButton(_ node: VPNNode, subscriptionID: UUID?, selected: Bool) -> some View {
        let disabled = subscriptionActionsDisabled
        let grouped = subscriptionID != nil
        let result = controller.probeResults[node.id]?.displayText
        let pending = result == nil && controller.allNodeTestProgress?.nodeIDs.contains(node.id) == true
        return Button { controller.selectNode(node.id, in: subscriptionID) } label: {
            HStack(spacing: 10) {
                if grouped || selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AppPalette.cyan)
                        .opacity(selected ? 1 : 0)
                        .accessibilityHidden(true)
                }
                Text(node.name)
                    .font(.callout.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(pending ? "…" : result ?? "—")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 37, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(InteractiveHover())
        .background(selected ? AppPalette.cyan.opacity(0.10) : .white.opacity(grouped ? 0 : 0.04),
                    in: RoundedRectangle(cornerRadius: grouped ? 0 : 8))
        .disabled(disabled)
        .opacity(disabled ? 0.6 : 1)
        .help("Connect to " + node.name)
        .accessibilityLabel("Connect to " + node.name)
        .accessibilityValue([selected ? "Current server" : nil, pending ? "Measuring latency" : result]
            .compactMap { $0 }.joined(separator: ", "))
    }
}

private struct BackgroundConnectionStatusView: View {
    @ObservedObject var controller: VPNController

    var body: some View {
        HStack(spacing: 10) {
            if controller.hasDirectDNSWarning {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.small)
                    .accessibilityHidden(true)
            }
            Text(controller.connectionStatusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("vpn.connection.progress")
    }
}

private struct MainView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var controller: VPNController
    @ObservedObject var speedMonitor: SpeedMonitor
    @Environment(\.openWindow) private var openWindow

    private var primaryActionTitle: String {
        if controller.state.subscription.isEmpty { return "Add subscription" }
        if !controller.isInstalled || controller.state.selectedNodeID == nil { return "Install and set up" }
        return controller.state.desiredOn ? "Disconnect" : "Connect"
    }

    var body: some View {
        ZStack {
            AppPalette.background.ignoresSafeArea()

            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Text("matveevVpn")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Toggle(controller.state.rules.mode == .selective ? "Selective" : "All traffic", isOn: Binding(
                        get: { controller.state.rules.mode == .selective },
                        set: { controller.changeMode($0 ? .selective : .all) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(AppPalette.blue)
                    .disabled(!controller.isInstalled || controller.isBusy || controller.needsUpgrade || controller.state.selectedNodeID == nil)
                    .help("On uses selective routing rules. Off sends all traffic through the VPN.")
                    .modifier(InteractiveHover())
                }
                .frame(minHeight: 32)

                if controller.needsUpgrade || controller.isUpdatingComponent {
                    HStack {
                        if controller.isUpdatingComponent {
                            ProgressView().controlSize(.small)
                            Text("Updating the VPN component…")
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("Relaunch the app to update the VPN component.")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(11)
                    .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 13))
                }

                if controller.isBusy {
                    Text(controller.message).font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                NodeListView(controller: controller)

                if (controller.isConnecting || controller.hasDirectDNSWarning) && !controller.isBusy {
                    BackgroundConnectionStatusView(controller: controller)
                }

                if controller.isRecovering {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Automatic recovery is running")
                            .font(.caption)
                        Spacer()
                        Button(controller.isStoppingRecovery ? "Stopping…" : "Stop Recovery") { controller.cancelAutomaticRecovery() }
                            .buttonStyle(HoverButtonStyle(prominent: true))
                            .disabled(controller.isStoppingRecovery)
                    }
                    .padding(9)
                    .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                }

                if !controller.failureReport.isEmpty {
                    HStack {
                        Label(controller.failureReport, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                        Spacer()
                        Button { controller.exportLog() } label: { Image(systemName: "square.and.arrow.up") }
                            .help("Export unfiltered application log")
                            .accessibilityLabel("Export unfiltered application log")
                    }
                }

                TrafficSummaryView(monitor: speedMonitor, controller: controller)

                HStack(spacing: 16) {
                    ActionIconButton(systemName: "arrow.triangle.branch", title: "Routing rules") {
                        openWindow(id: "routing")
                    }
                    .disabled(!controller.isInstalled || controller.state.selectedNodeID == nil || controller.isBusy || controller.needsUpgrade)

                    ActionIconButton(systemName: "power", title: primaryActionTitle, active: controller.hasVPNConnection, loading: controller.isBusy) {
                        if !controller.isInstalled || controller.state.selectedNodeID == nil {
                            controller.openSetup()
                            openWindow(id: "connection")
                        } else {
                            controller.run(controller.state.desiredOn ? "off" : "on")
                        }
                    }
                    .disabled(controller.isBusy || (controller.needsUpgrade && !controller.state.desiredOn))
                    .accessibilityValue(controller.connectionStatusText)

                    ActionIconButton(systemName: "gearshape", title: "Settings and diagnostics") { openWindow(id: "settings") }
                    .disabled(controller.isBusy)
                }
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(16)
        }
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .preferredColorScheme(.dark)
        .buttonStyle(HoverButtonStyle())
        .onAppear {
            if controller.showConnection { openWindow(id: "connection") }
        }
        .onChange(of: controller.showConnection) { presented in
            if presented { openWindow(id: "connection") }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                controller.refresh()
            }
        }
    }

}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var openMainWindow: (() -> Void)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let openMainWindow else { return true }
        openMainWindow()
        sender.activate(ignoringOtherApps: true)
        return false
    }
}

private struct MainWindowContent: View {
    let appDelegate: AppDelegate
    @ObservedObject var controller: VPNController
    @ObservedObject var speedMonitor: SpeedMonitor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MainView(controller: controller, speedMonitor: speedMonitor)
            .onAppear {
                appDelegate.openMainWindow = { openWindow(id: "main") }
            }
    }
}

@main
struct MatveevVPNApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = VPNController()
    @StateObject private var speedMonitor = SpeedMonitor()
    var body: some Scene {
        Window("matveevVpn", id: "main") {
            MainWindowContent(appDelegate: appDelegate, controller: controller, speedMonitor: speedMonitor)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        Window("Subscription", id: "connection") {
            ConnectionView(controller: controller)
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentSize)
        Window("Settings & Diagnostics", id: "settings") {
            SettingsView(controller: controller)
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentSize)
        Window("Routing rules", id: "routing") {
            RoutingRulesView(controller: controller)
                .background(WindowCloseControl(isBusy: controller.isBusy))
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentSize)
        MenuBarExtra("matveevVpn", systemImage: controller.hasVPNConnection ? "network.badge.shield.half.filled" : "network") {
            MenuContent(controller: controller)
        }
    }
}

private struct MenuContent: View {
    @ObservedObject var controller: VPNController
    @Environment(\.openWindow) private var openWindow
    var body: some View {
            Text(controller.connectionStatusText)
            Text(controller.selectedNode?.name ?? "Not selected")
            Button(controller.state.desiredOn ? "Turn Off" : "Turn On") { controller.run(controller.state.desiredOn ? "off" : "on") }
                .disabled(controller.isBusy || !controller.isInstalled || controller.state.selectedNodeID == nil || (controller.needsUpgrade && !controller.state.desiredOn))
            if controller.isRecovering {
                Button(controller.isStoppingRecovery ? "Stopping Automatic Recovery…" : "Stop Automatic Recovery") { controller.cancelAutomaticRecovery() }
                    .disabled(controller.isStoppingRecovery)
            }
            Button("Open matveevVpn") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
            Divider()
            Button("Quit") { NSApp.terminate(nil) }
    }
}
