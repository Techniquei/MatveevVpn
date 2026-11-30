import SwiftUI
import AppKit
import ServiceManagement
import Network
import UserNotifications
import CryptoKit

@MainActor
final class VPNController: ObservableObject {
    enum SubscriptionRefreshIssue {
        case failed, serverMissing

        var message: String {
            switch self {
            case .failed: return "Could not refresh. Using the saved servers."
            case .serverMissing: return "The provider removed the selected server."
            }
        }
    }

    struct NodeTestProgress {
        let nodeIDs: Set<String>
        var completed = 0
        var total: Int { nodeIDs.count }
    }

    static let releaseVersion = "1.4.3-beta.9"
    @Published var isBusy = false
    @Published private(set) var isRecovering = false
    @Published private(set) var isStoppingRecovery = false
    @Published var isInstalled = false
    @Published var isRunning = false
    @Published private(set) var runtimeStatus = "unavailable"
    @Published var needsUpgrade = false
    @Published private(set) var isUpdatingComponent = false
    @Published var message = "Checking status…"
    @Published var rulesMessage = ""
    @Published private(set) var automaticRoutingLastUpdate: Date?
    @Published var availableNodes: [VPNNode] = []
    @Published var state = SavedState()
    @Published var showConnection = false
    @Published var diagnostics = ""
    @Published var failureReport = ""
    @Published var candidateURL = ""
    @Published var candidateName = ""
    @Published private(set) var addingSubscription = false
    @Published private(set) var editingSubscriptionID: UUID?
    @Published var candidateNodes: [VPNNode] = []
    @Published var candidateID: String?
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var probeResults: [String: NodeProbeResult] = [:]
    @Published var testingNodes = false
    @Published private(set) var allNodeTestProgress: NodeTestProgress?
    @Published private(set) var subscriptionRefreshInterval: SubscriptionRefreshInterval
    @Published private(set) var subscriptionRefreshIssues: [UUID: SubscriptionRefreshIssue] = [:]
    @Published var notificationsEnabled = UserDefaults.standard.bool(forKey: "failureNotifications")
    @Published var autoFailoverEnabled = true
    @Published var happCompatibilityEnabled = false
    private var candidateSubscription = ""
    private var candidateLastRefresh: Date?
    private var loadedURL = ""
    private let store: StateStore
    private let defaults: UserDefaults
    private let subscriptionClock: () -> Date
    private let legacySubscriptionID = UUID()
    private let service = SystemService()
    private let coordinator: ConfigurationCoordinator
    private let adBlockRuleStore = AdBlockRuleStore()
    private var timer: Timer?
    private var loadFailed = false
    private var previouslyRunning: Bool?
    private var pendingConnectionFailure = false
    private var connectionCheck: Task<Void, Never>?
    private var nodeProbe: Task<Void, Never>?
    private var nodeBatch: Task<Void, Never>?
    private var subscriptionRefreshTask: Task<Void, Never>?
    private var subscriptionRetryAfter: [UUID: Date] = [:]
    private var healthCheck: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var adBlockRefresh: Task<Void, Never>?
    private var adBlockRulesNeedApply = false
    private var recoverySuppressedUntil = Date.distantPast
    private var nextRecoveryAttempt = Date.distantPast
    private var recoveryFailureNotified = false
    private var lastHealthCheck = Date.distantPast
    private var consecutiveHealthFailures = 0

    private static let healthCheckInterval: TimeInterval = 15
    private static let healthFailureThreshold = 3
    private static let maximumNodeSwitchesPerWindow = 3
    private static let failoverWindow: TimeInterval = 10 * 60
    private static let recoveryRetryInterval: TimeInterval = 30

    init(store: StateStore = StateStore(), defaults: UserDefaults = .standard, subscriptionClock: @escaping () -> Date = Date.init) {
        self.store = store
        self.defaults = defaults
        self.subscriptionClock = subscriptionClock
        defaults.register(defaults: ["subscriptionRefreshHours": SubscriptionRefreshInterval.everySixHours.rawValue])
        subscriptionRefreshInterval = SubscriptionRefreshInterval(rawValue: defaults.integer(forKey: "subscriptionRefreshHours")) ?? .everySixHours
        coordinator = ConfigurationCoordinator(store: store)
        _ = AppUpdater.shared
        UserDefaults.standard.register(defaults: ["automaticFailover": true, "happSubscriptionCompatibility": false])
        autoFailoverEnabled = UserDefaults.standard.bool(forKey: "automaticFailover")
        do { state = try store.load() }
        catch {
            message = "Could not load settings: \(error.localizedDescription)"
            AppLogger.shared.write("settings load failed: \(error.localizedDescription)")
            loadFailed = true
        }
        syncNotificationPreference()
        refresh()
        if !loadFailed && state.subscription.isEmpty {
            prepareConnection()
            showConnection = true
        }
        testNodes()
        if needsUpgrade && !loadFailed {
            repair()
        } else {
            reconcileInstalledConfiguration()
        }
        AppLogger.shared.write("app \(Self.releaseVersion) started; automatic failover \(autoFailoverEnabled ? "enabled" : "disabled")")
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let controller = self else { return }
            Task { @MainActor in
                controller.refresh()
                controller.refreshSubscriptionsIfNeeded()
            }
        }
    }

    // Service retrying is independent of a foreground UI operation. Keep its
    // progress visible without making the interface busy or disabling Disconnect.
    var isConnecting: Bool {
        state.desiredOn && isInstalled && !hasVPNConnection && !needsUpgrade && state.selectedNodeID != nil
    }

    var hasDirectDNSWarning: Bool {
        state.desiredOn && isInstalled && !needsUpgrade && runtimeStatus == "waiting for direct DNS"
    }

    var hasVPNConnection: Bool { isRunning || hasDirectDNSWarning }
    var connectionDiagnostics: String? { service.connectionDiagnostics }

    var connectionStatusText: String {
        if hasDirectDNSWarning { return "VPN connected. Direct DNS check failed." }
        if isRunning { return "Connected" }
        guard isConnecting else { return "Disconnected" }
        switch runtimeStatus {
        case "starting": return "Connecting…"
        case "recovering": return "Restoring VPN connection…"
        case "waiting for network": return "Waiting for network…"
        case "waiting for VPN DNS": return "Direct DNS is ready. Waiting for VPN DNS…"
        case "waiting to retry": return "Waiting to retry automatically…"
        default: return "Waiting for the VPN service…"
        }
    }

    func refresh() {
        guard !isBusy else { return }
        isInstalled = service.installed
        isRunning = service.running
        runtimeStatus = service.runtimeStatus
        let wasRunning = previouslyRunning
        // launchd may not have published its first status yet when the UI opens.
        if wasRunning == nil && !isRunning && state.desiredOn {
            nextRecoveryAttempt = Date().addingTimeInterval(SystemService.operationTimeout)
            message = "Connecting…"
        }
        let recoverySuppressed = Date() < recoverySuppressedUntil
        if wasRunning == true && !isRunning && state.desiredOn && !recoverySuppressed && !service.isConnecting {
            AppLogger.shared.write("VPN runtime stopped unexpectedly")
            message = autoFailoverEnabled ? "Connection interrupted. Starting safe recovery…" : "VPN connection interrupted."
            if notificationsEnabled {
                notify("VPN connection interrupted", autoFailoverEnabled ? "Trying to restore the connection safely." : "Open matveevVpn to check the service.")
            }
        }
        if wasRunning == false && isRunning {
            lastHealthCheck = .distantPast
            if pendingConnectionFailure {
                pendingConnectionFailure = false
                failureReport = ""
                message = "Connected."
            } else if failureReport.isEmpty { message = "" }
        }
        previouslyRunning = isRunning
        needsUpgrade = isInstalled && service.currentVersion != SystemService.version
        availableNodes = (try? Subscription.nodes(state.subscription)) ?? []
        if message == "Checking status…" {
            message = isInstalled && state.selectedNodeID != nil ? "" : "Add a subscription to get started."
        }
        if !recoverySuppressed && !isRunning && state.desiredOn && isInstalled && !needsUpgrade {
            if service.isConnecting {
                message = connectionStatusText
            } else {
                beginAutomaticRecovery(reason: "the VPN runtime stopped")
            }
        } else if isRunning && !needsUpgrade {
            scheduleHealthCheckIfNeeded()
            scheduleAdBlockRefreshIfNeeded()
        }
    }
    var activeSubscription: SavedSubscription? {
        state.activeSubscription(legacyID: legacySubscriptionID)
    }

    var savedSubscriptions: [SavedSubscription] {
        (activeSubscription.map { [$0] } ?? []) + (state.otherSubscriptions ?? [])
    }

    var editingInactiveSubscription: Bool {
        editingSubscriptionID != nil && editingSubscriptionID != activeSubscription?.id
    }

    var editingSubscriptionLastRefresh: Date? {
        editingSubscriptionID.flatMap { subscription(withID: $0)?.lastRefresh }
    }

    private func subscription(withID id: UUID) -> SavedSubscription? {
        if let activeSubscription, activeSubscription.id == id { return activeSubscription }
        return state.otherSubscriptions?.first { $0.id == id }
    }

    func openSetup(adding: Bool = false, editing id: UUID? = nil, reload: Bool = false) {
        if !showConnection {
            let profile = id.flatMap { subscription(withID: $0) }
            if id != nil && profile == nil { return }
            prepareConnection(adding: adding, profile: profile)
            showConnection = true
            if reload { fetchSubscription() }
        }
    }
    var selectedNode: VPNNode? {
        availableNodes.first { $0.id == state.selectedNodeID }
    }
    var unselectedNodes: [VPNNode] {
        availableNodes.filter { $0.id != state.selectedNodeID }
    }
    func loadAutomaticRoutingUpdate() {
        automaticRoutingLastUpdate = service.automaticRoutingLastUpdate
    }

    private func perform(_ operationName: String = "Apply changes", allowRecovery: Bool = false, _ operation: @escaping (Date) async throws -> Void) {
        guard !isBusy, !loadFailed || allowRecovery else { return }
        let deadline = Date().addingTimeInterval(SystemService.operationTimeout)
        isBusy = true
        nextRecoveryAttempt = .distantPast
        recoveryFailureNotified = false
        failureReport = ""
        pendingConnectionFailure = false
        message = "Applying changes…"
        AppLogger.shared.write("operation started: \(operationName)")
        Task {
            do {
                try await operation(deadline)
                message = ""
                AppLogger.shared.write("operation completed: \(operationName)")
            }
            catch {
                if let recovered = try? store.load() { state = recovered }
                recoverySuppressedUntil = Date().addingTimeInterval(30)
                AppLogger.shared.write("automatic recovery suppressed for 30 seconds after failed operation: \(operationName)")
                message = error.localizedDescription; rulesMessage = message
                failureReport = error.localizedDescription
                pendingConnectionFailure = operationName == "Connect VPN"
                let report = makeLogReport(operation: operationName, error: error)
                Task { AppLogger.shared.write(report + "\n" + (await connectionContext())) }
            }
            isBusy = false
            refresh()
        }
    }

    private func commit(_ next: SavedState, until deadline: Date) async throws {
        state = try await coordinator.apply(next, previous: state, until: deadline)
        checkConnection()
    }

    private func reconcileInstalledConfiguration() {
        guard !loadFailed, service.installed, service.currentVersion == SystemService.version,
              state.selectedNodeID != nil, !state.subscription.isEmpty else { return }
        let snapshot = state
        Task {
            do {
                let deadline = Date().addingTimeInterval(SystemService.operationTimeout)
                let stage = try temporaryDirectory()
                defer { try? FileManager.default.removeItem(at: stage) }
                let config = try await self.service.generate(snapshot, at: stage, until: deadline)
                guard self.state.subscription == snapshot.subscription,
                      self.state.selectedNodeID == snapshot.selectedNodeID, self.state.rules == snapshot.rules,
                      self.state.preferSingBoxReality == snapshot.preferSingBoxReality,
                      !self.service.configurationMatches(config), !self.isBusy, !self.service.isConnecting else { return }
                self.isBusy = true
                self.message = "Updating the installed configuration…"
                defer { self.isBusy = false; self.refresh() }
                try await self.service.deploy(config, until: deadline)
                self.message = "Configuration updated."
                self.checkConnection()
            } catch {
                self.recoverySuppressedUntil = Date().addingTimeInterval(30)
                AppLogger.shared.write("automatic recovery suppressed for 30 seconds after installed-configuration reconciliation failed")
                self.message = "Could not update the installed configuration: \(error.localizedDescription)"
            }
        }
    }

    func run(_ action: String) {
        perform(action == "off" ? "Disconnect VPN" : "Connect VPN") { deadline in
            let wasRunning = self.service.running
            var next = self.state
            next.desiredOn = action != "off"
            if action != "off" && self.needsUpgrade {
                try await self.commit(next, until: deadline)
                return
            }
            if action != "off" {
                try self.store.save(next)
                self.state = next
            }
            do { try await self.service.send(action, until: deadline) }
            catch {
                if action == "off" { try? await self.service.send(wasRunning ? "on" : "off", until: deadline) }
                throw error
            }
            if action == "off" {
                do { try self.store.save(next) }
                catch { try? await self.service.send(wasRunning ? "on" : "off", until: deadline); throw error }
            }
            self.state = next
            if action == "off" {
                self.consecutiveHealthFailures = 0
                self.nextRecoveryAttempt = .distantPast
                self.recoveryFailureNotified = false
            }
            self.checkConnection()
        }
    }
    func changeMode(_ mode: RoutingMode) {
        var next = state; next.rules.mode = mode
        perform { deadline in try await self.commit(next, until: deadline) }
    }
    func setPreferSingBoxReality(_ enabled: Bool) {
        guard isInstalled, !needsUpgrade, state.selectedNodeID != nil,
              enabled != (state.preferSingBoxReality == true) else { return }
        var next = state
        next.preferSingBoxReality = enabled ? true : nil
        perform("Change REALITY engine") { deadline in
            try await self.commit(next, until: deadline)
        }
    }
    func applyRoutingRules(automaticRoutingEnabled: Bool, automaticServices: Set<String>, adBlockingEnabled: Bool, domains: [String]) {
        var next = state
        func clean(_ lines: [String]) -> [String] {
            var seen = Set<String>()
            return lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && !$0.hasPrefix("#") && seen.insert($0).inserted }
        }
        next.rules.domains = clean(domains).map { $0.lowercased() }
        next.rules.automaticRoutingEnabled = automaticRoutingEnabled
        next.rules.automaticServices = AutomaticRoutingCatalog.services.filter(automaticServices.contains)
        next.rules.adBlockingEnabled = adBlockingEnabled
        perform { deadline in try await self.commit(next, until: deadline); self.rulesMessage = "Rules applied." }
    }
    func selectNode(_ id: String, in subscriptionID: UUID? = nil) {
        var next = state
        if let subscriptionID, subscriptionID != activeSubscription?.id {
            guard !showConnection, !needsUpgrade,
                  let profile = state.otherSubscriptions?.first(where: { $0.id == subscriptionID }),
                  let nodes = try? Subscription.nodes(profile.content),
                  nodes.contains(where: { $0.id == id }) else { return }
            next.archiveActiveSubscription(legacyID: legacySubscriptionID)
            next.activateSubscription(profile)
        } else {
            guard state.selectedNodeID != id || !state.desiredOn || !isRunning else { return }
        }
        next.selectedNodeID = id
        next.desiredOn = true
        perform("Connect to server") { deadline in
            try await self.commit(next, until: deadline)
            self.probeCandidateNode(id)
        }
    }
    private func prepareConnection(adding: Bool = false, profile: SavedSubscription? = nil) {
        let profile = adding ? nil : profile ?? activeSubscription
        addingSubscription = adding
        editingSubscriptionID = profile?.id
        happCompatibilityEnabled = adding ? false : profile?.happCompatibility ?? legacyHappCompatibility
        candidateName = profile?.name ?? ""
        candidateURL = profile?.url ?? ""
        loadedURL = candidateURL
        candidateSubscription = profile?.content ?? ""
        candidateLastRefresh = profile?.lastRefresh
        candidateNodes = (try? Subscription.nodes(candidateSubscription)) ?? []
        candidateID = profile?.selectedNodeID
    }
    var isInitialSetup: Bool { state.subscription.isEmpty }

    func installInitialComponent() {
        guard isInitialSetup, !service.installed else { return }
        var next = state
        next.selectedNodeID = nil
        next.desiredOn = false
        perform("Install system component") { deadline in
            self.message = "Waiting for administrator approval and installing the system component…"
            self.state = try await self.coordinator.apply(next, previous: self.state, until: deadline)
        }
    }

    var canApplySubscription: Bool {
        let input = candidateURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.isEmpty {
            return editingSubscriptionID != nil && loadedURL.isEmpty && !candidateSubscription.isEmpty && candidateID != nil
                && editingSubscriptionID.flatMap { subscription(withID: $0)?.url } == ""
        }
        return input != loadedURL || candidateID != nil
    }

    func fetchSubscription() {
        let input = candidateURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let useHappCompatibility = happCompatibilityEnabled
        perform("Load subscription") { _ in
            try await self.loadCandidateSubscription(input, useHappCompatibility: useHappCompatibility)
        }
    }

    private func loadCandidateSubscription(_ input: String, useHappCompatibility: Bool) async throws {
        message = "Loading subscription…"
        let (decoded, nodes) = try await loadSubscription(input, useHappCompatibility: useHappCompatibility)
        let original = editingSubscriptionID.flatMap { subscription(withID: $0) }
        let originalNodes = original.flatMap { try? Subscription.nodes($0.content) } ?? []
        let old = originalNodes.first { $0.id == original?.selectedNodeID }
        candidateSubscription = decoded
        candidateLastRefresh = subscriptionClock()
        candidateNodes = nodes
        candidateID = old == nil ? nodes.first?.id : old.flatMap { Subscription.matchingNode($0, in: nodes)?.id }
        candidateURL = input
        loadedURL = input
    }

    private func loadSubscription(_ input: String, useHappCompatibility: Bool) async throws -> (String, [VPNNode]) {
        let data: Data
        if Subscription.linkProtocol(input) != nil {
            data = Data(input.utf8)
        } else {
            guard let url = Subscription.httpsURL(input) else {
                throw VPNError.message("Enter an HTTPS subscription URL, VLESS link or Hysteria 2 link.")
            }
            let deviceID = useHappCompatibility ? Self.happDeviceID(for: url) : nil
            data = try await SubscriptionFetcher.fetch(
                url,
                as: useHappCompatibility ? .happ : .matveevVpn,
                deviceID: deviceID
            )
        }
        let decoded = try Subscription.decode(data, allowHappJSON: useHappCompatibility)
        let nodes = try Subscription.nodes(decoded)
        if nodes.allSatisfy({ $0.port == 1 && $0.name.localizedCaseInsensitiveContains("not supported") }) {
            let message = useHappCompatibility
                ? "The provider rejected the Happ-compatible request or device identifier. Check the subscription's device limit."
                : "This provider requires Happ subscription compatibility. Enable it and reload the subscription."
            throw VPNError.message(message)
        }
        return (decoded, nodes)
    }
    func setHappCompatibility(_ enabled: Bool) {
        happCompatibilityEnabled = enabled
        loadedURL = ""
    }

    private var legacyHappCompatibility: Bool {
        UserDefaults.standard.bool(forKey: "happSubscriptionCompatibility")
    }

    private static func happDeviceID(for url: URL) -> String {
        let defaults = UserDefaults.standard
        let scope = (url.host ?? url.absoluteString).lowercased()
        let scopeKey = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        var identifiers = defaults.dictionary(forKey: "happSubscriptionDeviceIDs") as? [String: String] ?? [:]
        if let existing = identifiers[scopeKey],
           existing.range(of: "^[A-Za-z0-9=-]{10,64}$", options: .regularExpression) != nil {
            return existing
        }
        let generated = "mvp-" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        identifiers[scopeKey] = generated
        defaults.set(identifiers, forKey: "happSubscriptionDeviceIDs")
        return generated
    }
    func applySubscription() {
        let input = candidateURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = candidateName.trimmingCharacters(in: .whitespacesAndNewlines)
        let useHappCompatibility = happCompatibilityEnabled
        perform(isInstalled ? "Apply subscription" : "Install and connect") { deadline in
            let editedID = self.editingSubscriptionID
            if !input.isEmpty && self.savedSubscriptions.contains(where: { $0.id != editedID && $0.url == input }) {
                throw VPNError.message("This subscription is already saved.")
            }
            if input != self.loadedURL || self.candidateSubscription.isEmpty {
                try await self.loadCandidateSubscription(input, useHappCompatibility: useHappCompatibility)
            }
            guard let selectedID = self.candidateID else {
                throw VPNError.message("Your previous node is missing. Choose a replacement.")
            }
            var next = self.state
            let profile = SavedSubscription(id: editedID ?? UUID(), name: name.isEmpty ? nil : name,
                                            url: input, content: self.candidateSubscription, selectedNodeID: selectedID,
                                            lastRefresh: self.candidateLastRefresh, happCompatibility: useHappCompatibility)
            if self.editingInactiveSubscription {
                guard let index = next.otherSubscriptions?.firstIndex(where: { $0.id == editedID }) else {
                    throw VPNError.message("This subscription was removed.")
                }
                next.otherSubscriptions?[index] = profile
                try self.store.save(next)
                self.state = next
                self.clearSubscriptionRefreshIssue(for: profile.id)
                self.showConnection = false
                return
            }
            if self.addingSubscription {
                if next.subscriptionHappCompatibility == nil {
                    next.subscriptionHappCompatibility = self.legacyHappCompatibility
                }
                next.archiveActiveSubscription(legacyID: self.legacySubscriptionID)
                next.desiredOn = true
            }
            next.activateSubscription(profile)
            if !self.isInstalled || self.state.selectedNodeID == nil { next.desiredOn = true }
            self.message = self.isInstalled ? "Applying subscription…" : "Installing the system component…"
            try await self.commit(next, until: deadline)
            self.clearSubscriptionRefreshIssue(for: profile.id)
            self.showConnection = false
            self.probeCandidateNode(selectedID)
        }
    }

    func switchSubscription(to id: UUID) {
        guard !showConnection, !needsUpgrade,
              let profile = state.otherSubscriptions?.first(where: { $0.id == id }) else { return }
        var next = state
        next.archiveActiveSubscription(legacyID: legacySubscriptionID)
        next.activateSubscription(profile)
        perform("Switch subscription") { deadline in
            try await self.commit(next, until: deadline)
            self.refresh()
            self.probeCandidateNode(next.selectedNodeID)
        }
    }

    // A nil ID refers to the active subscription, including older settings.
    func removeSubscription(_ id: UUID?) {
        guard !showConnection, !needsUpgrade, let active = activeSubscription else { return }
        var next = state
        if let id, id != active.id {
            guard next.otherSubscriptions?.contains(where: { $0.id == id }) == true else { return }
            next.otherSubscriptions?.removeAll { $0.id == id }
            perform("Remove subscription") { _ in
                try self.store.save(next)
                self.state = next
                self.clearSubscriptionRefreshIssue(for: id)
            }
        } else {
            next.activateSubscription(next.otherSubscriptions?.last)
            perform("Remove active subscription") { deadline in
                try await self.commit(next, until: deadline)
                self.clearSubscriptionRefreshIssue(for: active.id)
                if self.isInitialSetup { self.openSetup() }
            }
        }
    }

    func setSubscriptionRefreshInterval(_ interval: SubscriptionRefreshInterval) {
        guard interval != subscriptionRefreshInterval else { return }
        subscriptionRefreshInterval = interval
        defaults.set(interval.rawValue, forKey: "subscriptionRefreshHours")
        subscriptionRefreshTask?.cancel()
        subscriptionRetryAfter.removeAll()
        refreshSubscriptionsIfNeeded()
    }

    func refreshSubscriptionsIfNeeded() {
        guard subscriptionRefreshTask == nil, canApplySubscriptionRefresh, subscriptionRefreshInterval != .off else { return }
        let now = subscriptionClock()
        let due = savedSubscriptions.filter {
            Subscription.httpsURL($0.url) != nil &&
                subscriptionRefreshInterval.isDue(since: $0.lastRefresh, at: now) &&
                now >= (subscriptionRetryAfter[$0.id] ?? .distantPast)
        }
        guard !due.isEmpty else { return }
        subscriptionRefreshTask = Task {
            defer { subscriptionRefreshTask = nil }
            for profile in due {
                guard !Task.isCancelled, canApplySubscriptionRefresh else { return }
                guard subscription(withID: profile.id) == profile else { continue }
                await refreshSubscription(profile)
            }
        }
    }

    private var canApplySubscriptionRefresh: Bool {
        !loadFailed && !isBusy && !showConnection && !needsUpgrade && recoveryTask == nil
    }

    private func refreshSubscription(_ profile: SavedSubscription) async {
        do {
            let (content, nodes) = try await loadSubscription(profile.url, useHappCompatibility: profile.happCompatibility ?? legacyHappCompatibility)
            guard !Task.isCancelled, canApplySubscriptionRefresh, subscription(withID: profile.id) == profile else { return }
            let old = try Subscription.nodes(profile.content).first { $0.id == profile.selectedNodeID }
            let selected = profile.selectedNodeID == nil ? nodes.first : old.flatMap { Subscription.matchingNode($0, in: nodes) }
            guard let selected else {
                recordSubscriptionRefreshIssue(.serverMissing, for: profile.id)
                return
            }
            let refreshed = SavedSubscription(id: profile.id, name: profile.name, url: profile.url, content: content,
                                              selectedNodeID: selected.id, lastRefresh: subscriptionClock(),
                                              happCompatibility: profile.happCompatibility)
            var next = state
            if activeSubscription?.id == profile.id {
                next.activateSubscription(refreshed)
                // Only the selected server's connection parameters affect the generated config.
                let oldLink = old.flatMap { subscriptionLink($0, in: profile.content) }
                let newLink = subscriptionLink(selected, in: content)
                if oldLink != newLink {
                    guard isInstalled, !isConnecting else {
                        subscriptionRetryAfter[profile.id] = subscriptionClock().addingTimeInterval(60)
                        return
                    }
                    try await applyActiveSubscriptionRefresh(next)
                } else {
                    try store.save(next)
                    state = next
                }
            } else if let index = next.otherSubscriptions?.firstIndex(where: { $0.id == profile.id }) {
                next.otherSubscriptions?[index] = refreshed
                try store.save(next)
                state = next
            }
            clearSubscriptionRefreshIssue(for: profile.id)
            refresh()
        } catch {
            guard !Task.isCancelled, subscription(withID: profile.id) == profile else { return }
            recordSubscriptionRefreshIssue(.failed, for: profile.id)
            AppLogger.shared.write("Automatic subscription refresh failed: \(error.localizedDescription)")
        }
    }

    private func applyActiveSubscriptionRefresh(_ next: SavedState) async throws {
        let previousMessage = message
        isBusy = true
        message = "Updating subscription…"
        defer {
            message = previousMessage
            isBusy = false
        }
        // Once deployment starts, finish the transaction even if the interval changes.
        let deployment = Task { try await self.commit(next, until: Date().addingTimeInterval(SystemService.operationTimeout)) }
        do { try await deployment.value }
        catch {
            if let recovered = try? store.load() { state = recovered }
            recoverySuppressedUntil = Date().addingTimeInterval(30)
            throw error
        }
    }

    private func subscriptionLink(_ node: VPNNode, in content: String) -> Substring? {
        content.split(whereSeparator: \.isNewline)[node.index - 1].split(separator: "#", maxSplits: 1).first
    }

    private func recordSubscriptionRefreshIssue(_ issue: SubscriptionRefreshIssue, for id: UUID) {
        subscriptionRefreshIssues[id] = issue
        subscriptionRetryAfter[id] = subscriptionClock().addingTimeInterval(15 * 60)
    }

    private func clearSubscriptionRefreshIssue(for id: UUID) {
        subscriptionRefreshIssues.removeValue(forKey: id)
        subscriptionRetryAfter.removeValue(forKey: id)
    }
    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch { message = "Could not change launch at login: \(error.localizedDescription)" }
    }
    func setNotifications(_ enabled: Bool) {
        notificationsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "failureNotifications")
        guard enabled else { return }

        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            let allowed: Bool
            if status == .authorized || status == .provisional {
                allowed = true
            } else if status == .notDetermined {
                allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            } else {
                allowed = false
            }
            guard UserDefaults.standard.bool(forKey: "failureNotifications") else { return }
            notificationsEnabled = allowed
            UserDefaults.standard.set(allowed, forKey: "failureNotifications")
            if !allowed {
                message = "Notifications are disabled for matveevVpn in System Settings."
            }
        }
    }

    func setAutoFailover(_ enabled: Bool) {
        autoFailoverEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "automaticFailover")
        consecutiveHealthFailures = 0
        AppLogger.shared.write("automatic failover \(enabled ? "enabled" : "disabled")")
    }

    private func scheduleAdBlockRefreshIfNeeded() {
        guard adBlockRefresh == nil, !isBusy, state.rules.adBlockingEnabled,
              adBlockRuleStore.needsRefresh || adBlockRulesNeedApply else { return }
        adBlockRefresh = Task {
            defer { self.adBlockRefresh = nil }
            do {
                if self.adBlockRuleStore.needsRefresh {
                    let changed = try await self.adBlockRuleStore.refresh()
                    self.adBlockRulesNeedApply = self.adBlockRulesNeedApply || changed
                    AppLogger.shared.write("HaGeZi advertising rules refreshed\(changed ? " and changed" : "")")
                }
                guard self.adBlockRulesNeedApply, self.state.rules.adBlockingEnabled,
                      self.service.running, !self.isBusy else { return }

                self.isBusy = true
                let deadline = Date().addingTimeInterval(SystemService.operationTimeout)
                self.message = "Updating advertising rules…"
                defer {
                    self.isBusy = false
                    self.message = ""
                    self.refresh()
                }
                let snapshot = self.state
                let stage = try temporaryDirectory()
                defer { try? FileManager.default.removeItem(at: stage) }
                let config = try await self.service.generate(snapshot, at: stage, until: deadline)
                if !self.service.configurationMatches(config) {
                    try await self.service.deploy(config, until: deadline)
                    self.checkConnection()
                }
                self.adBlockRulesNeedApply = false
            } catch {
                self.adBlockRulesNeedApply = false
                AppLogger.shared.write("HaGeZi advertising-rule refresh failed: \(error.localizedDescription)")
            }
        }
    }

    private func syncNotificationPreference() {
        guard notificationsEnabled else { return }
        Task { @MainActor in
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard UserDefaults.standard.bool(forKey: "failureNotifications") else { return }
            let allowed = status == .authorized || status == .provisional || status == .notDetermined
            notificationsEnabled = allowed
            UserDefaults.standard.set(allowed, forKey: "failureNotifications")
        }
    }
    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent(); content.title = title; content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "vpn-failure", content: content, trigger: nil))
    }
    func testNodes() {
        startNodeTest(availableNodes)
    }

    func testAllNodes() {
        guard allNodeTestProgress == nil else { return }
        var seen = Set<String>()
        let nodes = savedSubscriptions
            .flatMap { (try? Subscription.nodes($0.content)) ?? [] }
            .filter { seen.insert($0.id).inserted }
        guard !nodes.isEmpty else { return }
        nodeBatch?.cancel()
        probeResults = probeResults.filter { !seen.contains($0.key) }
        startNodeTest(nodes, progress: NodeTestProgress(nodeIDs: seen))
    }

    func testCandidateNodes() {
        startNodeTest(candidateNodes)
    }

    private func startNodeTest(_ nodes: [VPNNode], progress: NodeTestProgress? = nil) {
        guard !nodes.isEmpty, progress != nil || !testingNodes else { return }
        let previousBatch = nodeBatch
        let deadline = progress == nil ? Date().addingTimeInterval(SystemService.operationTimeout) : nil
        allNodeTestProgress = progress
        testingNodes = true
        AppLogger.shared.write("node latency check started; count=\(nodes.count)")
        nodeBatch = Task {
            await previousBatch?.value
            guard !Task.isCancelled else { return }
            var progress = progress
            if progress == nil {
                let measuredIDs = Set(nodes.map(\.id))
                probeResults = probeResults.filter { !measuredIDs.contains($0.key) }
            }
            var reachable = 0
            await withTaskGroup(of: (String, NodeProbeResult).self) { group in
                var iterator = nodes.makeIterator()
                func enqueue() {
                    guard !Task.isCancelled, let node = iterator.next() else { return }
                    let timeout = deadline.map { min(5, $0.timeIntervalSinceNow) } ?? 5
                    guard timeout > 0 else { return }
                    group.addTask { (node.id, await NodeProbe.measure(node, timeout: timeout)) }
                }
                for _ in 0..<4 { enqueue() }
                for await (id, result) in group {
                    guard !Task.isCancelled else { break }
                    self.probeResults[id] = result
                    if result.isReachable { reachable += 1 }
                    if progress != nil {
                        progress?.completed += 1
                        allNodeTestProgress = progress
                    }
                    enqueue()
                }
            }
            guard !Task.isCancelled else { return }
            AppLogger.shared.write("node latency check completed; reachable=\(reachable)/\(nodes.count)")
            self.testingNodes = false
            self.allNodeTestProgress = nil
            self.nodeBatch = nil
        }
    }
    private func probeNode(_ id: String) async {
        guard let node = (availableNodes + candidateNodes).first(where: { $0.id == id }) else {
            return
        }
        let result = await NodeProbe.measure(node)
        guard !Task.isCancelled, allNodeTestProgress?.nodeIDs.contains(id) != true else { return }
        probeResults[id] = result
        AppLogger.shared.write("node probe \(id.prefix(8)): \(result.displayText)")
    }

    func probeCandidateNode(_ id: String?) {
        nodeProbe?.cancel()
        guard let id else { return }
        nodeProbe = Task { await probeNode(id) }
    }

    private func scheduleHealthCheckIfNeeded() {
        guard healthCheck == nil, recoveryTask == nil, state.desiredOn, isInstalled, isRunning,
              Date().timeIntervalSince(lastHealthCheck) >= Self.healthCheckInterval else { return }
        lastHealthCheck = Date()
        healthCheck = Task {
            let healthy = await Self.tunnelDNSReachable()
            guard !Task.isCancelled else { return }
            self.healthCheck = nil
            guard !self.isBusy, self.state.desiredOn, self.service.running else { return }
            if healthy {
                if self.consecutiveHealthFailures > 0 {
                    AppLogger.shared.write("tunnel health restored after \(self.consecutiveHealthFailures) failed checks")
                }
                self.consecutiveHealthFailures = 0
                if self.nextRecoveryAttempt != .distantPast {
                    self.nextRecoveryAttempt = .distantPast
                    self.recoveryFailureNotified = false
                    self.failureReport = ""
                    self.message = "Connection restored on the current node."
                    AppLogger.shared.write("tunnel health confirmed recovery by the controller")
                }
            } else {
                self.consecutiveHealthFailures += 1
                AppLogger.shared.write("tunnel health check failed; consecutive=\(self.consecutiveHealthFailures)")
                if self.consecutiveHealthFailures >= Self.healthFailureThreshold {
                    // The controller verifies both DNS paths and owns restarts.
                    // Failover becomes eligible only after its node retry failed.
                    self.beginAutomaticRecovery(reason: "three tunnel health checks failed")
                }
            }
        }
    }

    private func beginAutomaticRecovery(reason: String) {
        guard autoFailoverEnabled, recoveryTask == nil, !isBusy, state.desiredOn,
              Date() >= recoverySuppressedUntil, Date() >= nextRecoveryAttempt,
              isInstalled, !needsUpgrade, service.runtimeStatus == "waiting to retry",
              state.selectedNodeID != nil else { return }
        healthCheck?.cancel()
        healthCheck = nil
        recoveryTask = Task {
            let deadline = Date().addingTimeInterval(SystemService.operationTimeout)
            self.isBusy = true
            self.isRecovering = true
            self.message = "Connection problem detected. Trying to recover…"
            AppLogger.shared.write("automatic recovery started: \(reason)")
            do {
                try await self.recoverConnection(until: deadline)
                try Task.checkCancellation()
                self.failureReport = ""
                self.nextRecoveryAttempt = .distantPast
                self.recoveryFailureNotified = false
            } catch is CancellationError {
                AppLogger.shared.write("automatic recovery cancelled by the user")
            } catch {
                if !Task.isCancelled && self.state.desiredOn {
                    self.scheduleRetryAfterRecoveryFailure(error)
                }
            }
            self.consecutiveHealthFailures = 0
            self.lastHealthCheck = Date()
            if !self.isStoppingRecovery {
                self.isBusy = false
                self.isRecovering = false
                self.recoveryTask = nil
                self.refresh()
            }
        }
    }

    func cancelAutomaticRecovery() {
        guard recoveryTask != nil, !isStoppingRecovery else { return }
        var next = state
        next.desiredOn = false
        state = next
        do { try store.save(next) }
        catch { AppLogger.shared.write("could not persist recovery cancellation: \(error.localizedDescription)") }
        recoverySuppressedUntil = Date().addingTimeInterval(30)
        nextRecoveryAttempt = .distantPast
        consecutiveHealthFailures = 0
        recoveryFailureNotified = false
        isStoppingRecovery = true
        recoveryTask?.cancel()
        message = "Stopping automatic recovery…"
        AppLogger.shared.write("user requested automatic recovery cancellation")
        Task {
            var stopped = false
            do {
                try await self.service.send("off")
                stopped = true
            }
            catch {
                AppLogger.shared.write("controller did not confirm recovery cancellation: \(error.localizedDescription)\nDetails:\n\(self.rawErrorDetails(error))")
                stopped = self.service.runtimeStatus == "stopped"
                if !stopped {
                    var restored = self.state
                    restored.desiredOn = true
                    self.state = restored
                    try? self.store.save(restored)
                    self.failureReport = error.localizedDescription
                }
            }
            self.message = stopped
                ? "Automatic recovery stopped. VPN is off."
                : "Automatic recovery was cancelled, but the controller did not confirm that the VPN stopped. Try Turn Off or Repair Service."
            self.isStoppingRecovery = false
            self.isBusy = false
            self.isRecovering = false
            self.recoveryTask = nil
            self.refresh()
        }
    }

    private func recoverConnection(until deadline: Date) async throws {
        // Runtime restarts belong to the service. The UI only chooses another
        // node after the service confirms a failed node with working direct DNS.
        guard service.runtimeStatus == "waiting to retry" else { return }

        let currentID = state.selectedNodeID
        let alternatives = availableNodes.filter { $0.id != currentID }.sorted { lhs, rhs in
            let left = probeResults[lhs.id]
            let right = probeResults[rhs.id]
            if left?.isReachable != right?.isReachable { return left?.isReachable == true }
            return (left?.latencyMilliseconds ?? Int.max) < (right?.latencyMilliseconds ?? Int.max)
        }

        var checked = 0
        for candidate in alternatives {
            guard checked < Self.maximumNodeSwitchesPerWindow else { break }
            checked += 1
            try Task.checkCancellation()
            try SystemService.checkDeadline(deadline)
            if service.runtimeStatus != "waiting to retry" { return }

            let probe = await NodeProbe.measure(candidate, timeout: min(3, deadline.timeIntervalSinceNow))
            try Task.checkCancellation()
            try SystemService.checkDeadline(deadline)
            probeResults[candidate.id] = probe
            AppLogger.shared.write("failover candidate \(candidate.id.prefix(8)) probe: \(probe.displayText)")
            guard probe.isReachable || probe.outcome == .unverified else { continue }
            guard service.runtimeStatus == "waiting to retry" else { return }
            guard consumeNodeSwitchBudget() else {
                throw VPNError.message("Automatic failover stopped: the limit of three node switches in 10 minutes was reached.")
            }

            var next = state
            next.selectedNodeID = candidate.id
            next.desiredOn = true
            AppLogger.shared.write("automatic failover switching to node \(candidate.id.prefix(8))")
            do {
                state = try await coordinator.apply(next, previous: state, until: deadline)
                let tunnelHealthy = await Self.tunnelDNSReachable(until: deadline)
                if service.running && tunnelHealthy {
                    message = "Automatically switched to \(candidate.name)."
                    AppLogger.shared.write("automatic failover succeeded on node \(candidate.id.prefix(8))")
                    if notificationsEnabled { notify("VPN node changed", "Connected to \(candidate.name).") }
                    return
                }
            } catch {
                AppLogger.shared.write("automatic failover node \(candidate.id.prefix(8)) failed: \(error.localizedDescription)")
            }
        }

        if service.isConnecting { return }
        throw VPNError.message("Automatic failover failed after \(checked) alternate-node attempts. The controller will keep retrying the current node.")
    }

    private func consumeNodeSwitchBudget() -> Bool {
        let key = "automaticFailoverSwitchTimestamps"
        let now = Date().timeIntervalSince1970
        var timestamps = (UserDefaults.standard.array(forKey: key) as? [Double] ?? [])
            .filter { now - $0 < Self.failoverWindow }
        guard timestamps.count < Self.maximumNodeSwitchesPerWindow else {
            UserDefaults.standard.set(timestamps, forKey: key)
            return false
        }
        timestamps.append(now)
        UserDefaults.standard.set(timestamps, forKey: key)
        return true
    }

    private func scheduleRetryAfterRecoveryFailure(_ error: Error) {
        nextRecoveryAttempt = Date().addingTimeInterval(Self.recoveryRetryInterval)
        let seconds = Int(Self.recoveryRetryInterval)
        let recoveryError = VPNError.message("VPN is still unavailable. Automatic recovery will retry in \(seconds) seconds. \(error.localizedDescription)")
        message = recoveryError.localizedDescription
        failureReport = recoveryError.localizedDescription
        let report = makeLogReport(operation: "Automatic connection recovery", error: recoveryError)
        Task { AppLogger.shared.write(report + "\n" + (await connectionContext())) }
        if notificationsEnabled && !recoveryFailureNotified {
            recoveryFailureNotified = true
            notify("VPN connection unavailable", "Automatic recovery will keep retrying every \(seconds) seconds.")
        }
    }

    func checkConnection() {
        connectionCheck?.cancel()
        let snapshot = state
        diagnostics = "Checking connection…"
        connectionCheck = Task {
            async let directIPv4 = Self.publicIP(endpoint: "https://api64.ipify.org")
            async let vpnIPv4 = Self.publicIP(endpoint: "https://api4.ipify.org")
            async let resolver = Self.systemDNS()
            async let tunnelResolver = Self.tunnelDNS()
            let (direct, vpn, dns, tunnelDNS) = await (directIPv4, vpnIPv4, resolver, tunnelResolver)
            guard !Task.isCancelled else { return }
            let path = direct != "unavailable" && vpn != "unavailable" ? (direct == vpn ? "same" : "different") : "unavailable"
            self.diagnostics = "Checked: \(Date().formatted())\nApp: \(Self.releaseVersion)\nController: \(self.service.currentVersion)\nSettings schema: \(snapshot.schemaVersion)\nMode: \(snapshot.rules.mode.rawValue)\nConnection status: \(self.service.runtimeStatus)\nSystem DNS: \(dns)\nVPN DNS: \(tunnelDNS)\nDirect IPv4: \(direct)\nVPN IPv4: \(vpn)\nVPN path: \(path)\nIPv6: disabled for compatibility\nService presets: \(snapshot.rules.automaticRoutingEnabled ? snapshot.rules.automaticServices.count : 0)\nAd blocking: \(snapshot.rules.adBlockingEnabled ? "on" : "off")\nDomain rules: \(snapshot.rules.domains.count)\nThe two IPv4 probes are explicitly routed through different outbounds and should normally report different addresses."
        }
    }
    private nonisolated static func publicIP(endpoint: String) async -> String {
        let result = await Command.run("/usr/bin/curl", ["-4", "-fsS", "--connect-timeout", "5", "--max-time", "12", "--max-filesize", "4096", endpoint])
        let value = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "0123456789abcdefABCDEF:.")
        return result.status == 0 && !value.isEmpty && value.count < 64 && value.unicodeScalars.allSatisfy { allowed.contains($0) } ? value : "unavailable"
    }
    private nonisolated static func systemDNS() async -> String {
        let result = await Command.run("/usr/sbin/scutil", ["--dns"])
        guard result.status == 0 else { return "unavailable" }
        var servers: [String] = []
        for line in result.output.split(separator: "\n") where line.contains("nameserver[") {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            if !value.isEmpty && !servers.contains(value) { servers.append(value) }
            if servers.count == 4 { break }
        }
        return servers.isEmpty ? "unavailable" : servers.joined(separator: ", ")
    }
    private nonisolated static func tunnelDNS(until deadline: Date = Date().addingTimeInterval(3)) async -> String {
        let result = await Command.run("/usr/bin/dig", ["+time=3", "+tries=1", "+short", "@198.18.0.2", "api4.ipify.org", "A"], timeout: deadline.timeIntervalSinceNow)
        let addresses = result.output.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        return result.status == 0 && !addresses.isEmpty ? "reachable" : "unavailable"
    }
    private nonisolated static func tunnelDNSReachable(until deadline: Date = Date().addingTimeInterval(3)) async -> Bool {
        await tunnelDNS(until: deadline) == "reachable"
    }
    func exportLog() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = AppLogger.exportFileName()
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            var contents = AppLogger.shared.contents()
            if let connectionDiagnostics = service.connectionDiagnostics {
                contents += "\nConnection diagnostics\n================================================\nCurrent controller status: \(service.runtimeStatus)\n\n\(connectionDiagnostics)\n"
            }
            if let runtime = service.recentRuntimeErrorDetails() {
                if !contents.hasSuffix("\n") { contents += "\n" }
                contents += "\nPrivileged VPN runtime diagnostics\n================================================\n\(runtime)\n"
            }
            let data = Data(contents.utf8)
            try data.write(to: destination, options: .atomic)
            message = "Diagnostic log exported."
            AppLogger.shared.write("diagnostic log exported as \(destination.lastPathComponent)")
        } catch {
            message = "Could not export the diagnostic log: \(error.localizedDescription)"
        }
    }

    private func makeLogReport(operation: String, error: Error) -> String {
        return "operation failed\nApp: \(Self.releaseVersion)\nOperation: \(operation)\nError: \(error.localizedDescription)\nController: \(service.currentVersion)\nRuntime status: \(service.runtimeStatus)\nTunnel: \(service.running ? "running" : "stopped")\nDetails:\n\(rawErrorDetails(error))"
    }

    private func rawErrorDetails(_ error: Error) -> String {
        (error as? VPNError)?.diagnosticDetails ?? "No additional error details were provided."
    }

    private func connectionContext() async -> String {
        async let networkInformation = Command.run("/usr/sbin/scutil", ["--nwi"])
        async let hardwarePorts = Command.run("/usr/sbin/networksetup", ["-listallhardwareports"])
        async let defaultRoute = Command.run("/sbin/route", ["-n", "get", "default"])
        let (network, hardware, route) = await (networkInformation, hardwarePorts, defaultRoute)
        let wifiDevice = Self.wifiDevice(from: hardware.output)
        let wifiPower: String
        if let wifiDevice {
            wifiPower = (await Command.run("/usr/sbin/networksetup", ["-getairportpower", wifiDevice])).output
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            wifiPower = "Wi-Fi device not found"
        }
        let connectivity = NodeProbe.physicalInterface(in: network.output) != nil ? "physical interface available" : "offline or no physical interface"
        return """
        Connection context:
        Connectivity: \(connectivity)
        Wi-Fi: \(wifiPower)
        Routing mode: \(state.rules.mode.rawValue)
        Desired VPN state: \(state.desiredOn ? "on" : "off")
        \(selectedNodeContext())
        scutil --nwi:
        \(network.output.trimmingCharacters(in: .whitespacesAndNewlines))
        Default route:
        \(route.output.trimmingCharacters(in: .whitespacesAndNewlines))
        Hardware ports:
        \(hardware.output.trimmingCharacters(in: .whitespacesAndNewlines))
        """
    }

    private func selectedNodeContext() -> String {
        guard let id = state.selectedNodeID,
              let node = availableNodes.first(where: { $0.id == id }) else { return "Selected node: unavailable" }
        if node.vpnProtocol == .hysteria2 {
            return """
            Selected node: \(node.name)
            Endpoint: \(node.host):\(node.port)
            Protocol: Hysteria 2
            Transport: QUIC over UDP
            Security: TLS
            Runtime core: sing-box
            """
        }
        let lines = state.subscription.split(whereSeparator: \.isNewline)
        guard node.index > 0, node.index <= lines.count else { return "Selected node: \(node.name)" }
        let raw = String(lines[node.index - 1])
        let components = URLComponents(string: raw)
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let transportValue = query["type"].flatMap { $0.isEmpty ? nil : $0 } ?? "raw"
        let transport = transportValue == "splithttp" ? "xhttp" : transportValue
        let security = query["security"].flatMap { $0.isEmpty ? nil : $0 } ?? "none"
        let useSingBoxReality = state.preferSingBoxReality == true && node.supportsSingBoxReality
        let core = !useSingBoxReality && (security == "reality" || transport == "xhttp") ? "Xray" : "sing-box"
        return """
        Selected node: \(node.name)
        Endpoint: \(node.host):\(node.port)
        Protocol: VLESS
        Transport: \(transport)
        Security: \(security)
        Flow: \(query["flow"] ?? "none")
        Runtime core: \(core)
        """
    }

    private nonisolated static func wifiDevice(from output: String) -> String? {
        var wifiPort = false
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Hardware Port:") {
                let name = line.dropFirst("Hardware Port:".count).trimmingCharacters(in: .whitespaces).lowercased()
                wifiPort = name.contains("wi-fi") || name.contains("airport")
            } else if wifiPort, line.hasPrefix("Device:") {
                return line.dropFirst("Device:".count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    func repair() {
        guard !isBusy, !loadFailed else { return }
        isUpdatingComponent = true
        perform("Update system component") { deadline in
            defer { self.isUpdatingComponent = false }
            self.message = "Updating the VPN component. Confirm the macOS administrator request…"
            let stage = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: stage) }
            let config = try await self.service.generate(self.state, at: stage, until: deadline)
            try await self.service.install(config, desiredOn: self.state.desiredOn)
            self.checkConnection()
        }
    }
    func resetSettings() {
        perform(allowRecovery: true) { deadline in
            if self.service.installed { try await self.service.send("reset", until: deadline) }
            let next = try self.store.freshState(); try self.store.save(next); self.state = next
            self.loadFailed = false
            try self.store.finishTransaction()
            UserDefaults.standard.removeObject(forKey: "automaticFailoverSwitchTimestamps")
            UserDefaults.standard.removeObject(forKey: "happSubscriptionCompatibility")
            self.subscriptionRefreshIssues.removeAll()
            self.subscriptionRetryAfter.removeAll()
            self.happCompatibilityEnabled = false
            self.setLogin(false)
            self.setNotifications(false)
            self.prepareConnection(); self.showConnection = true
        }
    }
    func runUninstall() {
        perform { _ in
            let script = self.service.payload.appendingPathComponent("uninstall-service.sh")
            let result = await Command.run("/bin/bash", [script.path, "--yes"])
            guard result.status == 0 else { throw VPNError.message("Uninstall was cancelled or failed.") }
            NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, error in
                if error == nil { DispatchQueue.main.async { NSApplication.shared.terminate(nil) } }
            }
        }
    }
}
