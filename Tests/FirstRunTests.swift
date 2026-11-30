import Foundation
import Combine

@main struct FirstRunTests {
    @MainActor static func main() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = "vless://11111111-1111-1111-1111-111111111111@first.example.invalid:443?security=tls#First"
        let second = "vless://22222222-2222-2222-2222-222222222222@second.example.invalid:443?security=tls#Second"
        let subscription = first + "\n" + second + "\n"
        let nodes = try Subscription.nodes(subscription)
        let defaultsName = "matveev-subscription-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        defaults.set(0, forKey: "subscriptionRefreshHours")
        func makeStore(_ name: String) -> StateStore {
            StateStore(directory: root.appendingPathComponent(name), legacyDirectory: root.appendingPathComponent("none"), runtimeHashFile: root.appendingPathComponent("no-runtime"))
        }
        func model(_ store: StateStore) -> VPNController {
            let result = VPNController(store: store, defaults: defaults)
            result.notificationsEnabled = false
            result.happCompatibilityEnabled = false
            result.autoFailoverEnabled = false
            return result
        }
        func wait(_ controller: VPNController) async throws {
            for _ in 0..<300 {
                if !controller.isBusy { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            fatalError("Setup did not finish within three seconds")
        }

        SystemService.reset()
        let freshStore = makeStore("fresh")
        let fresh = model(freshStore)
        fresh.toggleConnection()
        precondition(!fresh.isAddingSubscription && !fresh.isBusy && SystemService.installs == 0)
        fresh.beginAddingSubscription()
        precondition(fresh.isAddingSubscription && fresh.isInitialSetup && !fresh.canApplySubscription)
        SubscriptionFetcher.response = Data(subscription.utf8)
        fresh.candidateURL = "  https://subscription.example.invalid/test  \n"
        precondition(fresh.canApplySubscription, "A pasted URL must enable setup without loading nodes first")
        fresh.beginAddingSubscription()
        precondition(fresh.candidateURL == "  https://subscription.example.invalid/test  \n", "Focusing an open setup window must preserve its draft")
        fresh.applySubscription()
        fresh.applySubscription()
        try await wait(fresh)
        let saved = try freshStore.load()
        precondition(saved.subscriptionURL == "https://subscription.example.invalid/test")
        precondition(saved.selectedNodeID == nodes.first?.id && saved.desiredOn)
        precondition(!fresh.isAddingSubscription && fresh.failureReport.isEmpty)
        precondition(fresh.selectedNode?.id == nodes[0].id)
        precondition(fresh.unselectedNodes.map(\.id) == [nodes[1].id], "The pinned server must not be duplicated in the scrollable list")
        precondition(SubscriptionFetcher.requests == 1 && SystemService.installs == 1 && SystemService.actions == ["on"], "Double clicks must not duplicate the setup operation")

        SystemService.reset()
        let directStore = makeStore("direct")
        let direct = model(directStore)
        direct.beginAddingSubscription()
        direct.candidateURL = first
        direct.applySubscription()
        try await wait(direct)
        let directSaved = try directStore.load()
        precondition(directSaved.selectedNodeID == nodes.first?.id)
        precondition(SubscriptionFetcher.requests == 0, "Direct VLESS links must not require an HTTP fetch")

        for useSubscription in [false, true] {
            SystemService.reset()
            let hy2Store = makeStore(useSubscription ? "https-hysteria" : "direct-hysteria")
            let hy2 = model(hy2Store)
            let link = "hysteria2://test-password@vpn.example.invalid:27017?pinSHA256=\(String(repeating: "ab", count: 32))#Canada"
            SubscriptionFetcher.response = Data(Data(link.utf8).base64EncodedString().utf8)
            hy2.beginAddingSubscription()
            hy2.candidateURL = useSubscription ? "https://subscription.example.invalid/miniapp/sub/example" : link
            hy2.applySubscription()
            try await wait(hy2)
            let saved = try hy2Store.load()
            precondition(saved.desiredOn && saved.subscription == link + "\n")
            precondition(hy2.selectedNode?.vpnProtocol == .hysteria2 && hy2.failureReport.isEmpty)
            precondition(SubscriptionFetcher.requests == (useSubscription ? 1 : 0))
        }

        SystemService.reset()
        let retryStore = makeStore("retry")
        let retry = model(retryStore)
        retry.beginAddingSubscription()
        retry.candidateURL = "http://subscription.example.invalid/test"
        retry.applySubscription()
        try await wait(retry)
        precondition(SystemService.installs == 0 && !retry.failureReport.isEmpty)
        let invalidSaved = try retryStore.load()
        precondition(invalidSaved.subscription.isEmpty)
        retry.candidateURL = "https://subscription.example.invalid/test"
        SubscriptionFetcher.failure = true
        retry.applySubscription()
        try await wait(retry)
        precondition(SystemService.installs == 0 && retry.isAddingSubscription && retry.canApplySubscription)
        SubscriptionFetcher.failure = false
        SubscriptionFetcher.response = Data("not a subscription".utf8)
        retry.applySubscription()
        try await wait(retry)
        precondition(SystemService.installs == 0 && retry.isAddingSubscription)
        SubscriptionFetcher.response = Data(subscription.utf8)
        SystemService.cancelInstall = true
        retry.applySubscription()
        try await wait(retry)
        let cancelledSaved = try retryStore.load()
        precondition(cancelledSaved.subscription.isEmpty)
        precondition(retry.isAddingSubscription && retry.canApplySubscription && SystemService.actions.isEmpty)
        let requestsBeforeRetry = SubscriptionFetcher.requests
        SystemService.cancelInstall = false
        retry.applySubscription()
        try await wait(retry)
        let retriedSaved = try retryStore.load()
        precondition(retriedSaved.selectedNodeID == nodes.first?.id)
        precondition(!retry.isAddingSubscription && SubscriptionFetcher.requests == requestsBeforeRetry, "Retrying a cancelled install should reuse the validated subscription")

        SystemService.reset()
        SystemService.installedValue = true
        let existingStore = makeStore("existing")
        var old = SavedState()
        old.subscription = subscription
        old.subscriptionURL = "https://subscription.example.invalid/old"
        old.selectedNodeID = nodes[1].id
        try existingStore.save(old)
        let existing = model(existingStore)
        precondition(existing.selectedNode?.id == nodes[1].id)
        precondition(existing.unselectedNodes.map(\.id) == [nodes[0].id], "Remaining servers must keep subscription order")
        existing.toggleConnection()
        try await wait(existing)
        precondition(existing.state.desiredOn && !existing.isAddingSubscription && SystemService.installs == 0)
        existing.toggleConnection()
        try await wait(existing)
        precondition(!existing.state.desiredOn && !existing.isAddingSubscription)

        for desiredOn in [false, true] {
            SystemService.reset()
            let updateStore = makeStore("missing-component-\(desiredOn)")
            var before = old
            before.desiredOn = desiredOn
            before.otherSubscriptions = [
                SavedSubscription(id: UUID(), name: "Travel", url: first, content: first,
                                  selectedNodeID: nodes[0].id, lastRefresh: nil, happCompatibility: false)
            ]
            try updateStore.save(before)
            SystemService.cancelInstall = true
            let updated = model(updateStore)
            try await wait(updated)
            precondition(!updated.isAddingSubscription && !updated.failureReport.isEmpty && !updated.isInstalled)
            updated.refresh()
            precondition(SystemService.installs == 1 && updated.canToggleConnection && !updated.powerWillDisconnect)
            SystemService.cancelInstall = false
            if desiredOn {
                updated.toggleConnection()
                try await wait(updated)
                precondition(updated.isInstalled && SystemService.runningValue && !updated.isAddingSubscription)
            } else {
                let relaunched = model(updateStore)
                try await wait(relaunched)
                precondition(relaunched.isInstalled && !SystemService.runningValue && !relaunched.isAddingSubscription)
                relaunched.toggleConnection()
                try await wait(relaunched)
                precondition(SystemService.runningValue && !relaunched.isAddingSubscription)
            }
            let after = try updateStore.load()
            precondition(after.selectedNodeID == before.selectedNodeID && after.subscription == before.subscription)
            precondition(after.otherSubscriptions == before.otherSubscriptions && SystemService.installs == 2 && SubscriptionFetcher.requests == 0)
        }

        SystemService.reset()
        SystemService.installedValue = true
        let profilesStore = makeStore("subscriptions")
        var legacyProfile = old
        legacyProfile.desiredOn = false
        legacyProfile.subscriptionHappCompatibility = false
        try profilesStore.save(legacyProfile)
        let profiles = model(profilesStore)
        profiles.beginAddingSubscription()
        precondition(profiles.candidateURL.isEmpty && profiles.candidateID == nil)
        profiles.candidateURL = old.subscriptionURL
        profiles.applySubscription()
        try await wait(profiles)
        precondition(profiles.isAddingSubscription && profiles.state.otherSubscriptions == nil && SystemService.deployments == 0)
        SubscriptionFetcher.response = Data(first.utf8)
        profiles.candidateURL = "https://another-provider.example.invalid/feed"
        profiles.candidateName = " Travel "
        profiles.setHappCompatibility(true)
        profiles.applySubscription()
        try await wait(profiles)
        let added = try profilesStore.load()
        precondition(added.activeSubscriptionName == "Travel" && added.selectedNodeID == nodes[0].id)
        precondition(added.subscriptionHappCompatibility == true)
        precondition(added.desiredOn && SystemService.runningValue && added.rules == old.rules)
        guard let previousProfile = added.otherSubscriptions?.first else {
            fatalError("Adding a subscription must retain the previous one")
        }
        precondition(previousProfile.url == old.subscriptionURL && previousProfile.selectedNodeID == nodes[1].id)
        let requestsBeforeSwitch = SubscriptionFetcher.requests
        profiles.switchSubscription(to: previousProfile.id)
        try await wait(profiles)
        let switched = try profilesStore.load()
        precondition(switched.selectedNodeID == nodes[1].id && switched.otherSubscriptions?.first?.name == "Travel")
        precondition(switched.subscriptionHappCompatibility == false && switched.otherSubscriptions?.first?.happCompatibility == true)
        precondition(SubscriptionFetcher.requests == requestsBeforeSwitch, "Switching must use the saved servers")

        let travel = switched.otherSubscriptions!.first!
        profiles.run("off")
        try await wait(profiles)
        precondition(!profiles.state.desiredOn && !SystemService.runningValue)
        let deploymentsBeforeServerSelection = SystemService.deployments
        profiles.selectNode(nodes[1].id, in: travel.id)
        precondition(!profiles.isBusy, "A server from another profile cannot be selected in this profile")
        profiles.selectNode(nodes[0].id, in: travel.id)
        try await wait(profiles)
        precondition(profiles.savedSubscriptions.first?.id == travel.id && profiles.selectedNode?.id == nodes[0].id)
        precondition(profiles.state.desiredOn && SystemService.runningValue)
        precondition(SystemService.deployments == deploymentsBeforeServerSelection + 1,
                     "Selecting an inactive profile's server must activate it and connect in one transaction")
        profiles.switchSubscription(to: previousProfile.id)
        try await wait(profiles)

        profiles.removeSubscription(nil)
        try await wait(profiles)
        let afterRemovingActive = try profilesStore.load()
        precondition(afterRemovingActive.activeSubscriptionName == "Travel" && afterRemovingActive.otherSubscriptions?.isEmpty == true)
        precondition(afterRemovingActive.desiredOn && SystemService.runningValue)
        profiles.beginAddingSubscription()
        profiles.candidateURL = old.subscriptionURL
        profiles.applySubscription()
        try await wait(profiles)
        let deploymentsBeforeRemovingInactive = SystemService.deployments
        profiles.removeSubscription(afterRemovingActive.subscriptionID)
        try await wait(profiles)
        let afterRemovingInactive = try profilesStore.load()
        precondition(afterRemovingInactive.otherSubscriptions?.isEmpty == true && afterRemovingInactive.subscriptionURL == old.subscriptionURL)
        precondition(SystemService.deployments == deploymentsBeforeRemovingInactive, "Removing an inactive subscription must not reload the tunnel")
        profiles.removeSubscription(nil)
        try await wait(profiles)
        let afterRemovingLast = try profilesStore.load()
        precondition(afterRemovingLast.subscription.isEmpty && afterRemovingLast.selectedNodeID == nil)
        precondition(!afterRemovingLast.desiredOn && !SystemService.runningValue && SystemService.actions.last == "off")
        precondition(!profiles.isAddingSubscription && !profiles.canToggleConnection,
                     "Removing the last subscription must return to the empty main list")

        SystemService.reset()
        SystemService.installedValue = true
        let selectionStore = makeStore("selection")
        try selectionStore.save(old)
        let selection = model(selectionStore)
        selection.selectNode(nodes[0].id)
        try await wait(selection)
        let connected = try selectionStore.load()
        precondition(connected.selectedNodeID == nodes[0].id && connected.desiredOn && SystemService.runningValue, "Clicking a server must connect even when the VPN was off")
        precondition(SystemService.installs == 0 && SystemService.actions == ["on"])
        var listUpdates = 0
        let observation = selection.$availableNodes.dropFirst().sink { _ in listUpdates += 1 }
        selection.refresh()
        selection.refresh()
        precondition(listUpdates == 0, "Status polling must reuse the parsed server list")
        observation.cancel()
        let deploymentsBeforeClick = SystemService.deployments
        selection.selectNode(nodes[0].id)
        precondition(!selection.isBusy && SystemService.deployments == deploymentsBeforeClick, "Clicking an already connected server must not restart it")
        for _ in 0..<300 {
            if !selection.testingNodes { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(!selection.testingNodes)
        selection.probeResults["unrelated-server"] = NodeProbeResult(outcome: .reachable, latencyMilliseconds: 10, method: .icmp)
        selection.testNodes()
        selection.testNodes()
        precondition(selection.testingNodes)
        for _ in 0..<300 {
            if !selection.testingNodes { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(!selection.testingNodes && nodes.allSatisfy { selection.probeResults[$0.id] != nil })
        precondition(selection.state.selectedNodeID == nodes[0].id, "Checking latency must not change the selected server")
        precondition(AppLogger.shared.contents().split(separator: "\n").last(where: { $0.hasPrefix("node latency check completed;") }) == "node latency check completed; reachable=0/2",
                     "A batch summary must exclude results cached for other subscriptions")
        SystemService.routingUpdateValue = Date(timeIntervalSince1970: 1700000000)
        selection.loadAutomaticRoutingUpdate()
        precondition(selection.automaticRoutingLastUpdate == SystemService.routingUpdateValue)
        SystemService.routingUpdateValue = nil
        selection.loadAutomaticRoutingUpdate()
        precondition(selection.automaticRoutingLastUpdate == nil, "A missing date must not retain stale presentation state")

        Command.directInterfaceAvailable = true
        Command.holdNextPing = true
        selection.probeResults.removeValue(forKey: nodes[1].id)
        selection.selectNode(nodes[1].id)
        for _ in 0..<300 {
            if Command.pendingPing != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(Command.pendingPing != nil, "The selected node's latency probe must have started")
        precondition(!selection.isBusy && selection.isRunning && selection.message.isEmpty,
                     "A pending latency probe must not keep a successful connection busy")
        let committedWhileProbing = try selectionStore.load()
        precondition(selection.state.selectedNodeID == nodes[1].id && committedWhileProbing.selectedNodeID == nodes[1].id,
                     "The node must be committed before its latency probe completes")
        selection.selectNode(nodes[0].id)
        try await wait(selection)
        precondition(selection.state.selectedNodeID == nodes[0].id,
                     "Another node switch must be accepted while the previous latency probe is pending")
        Command.pendingPing?.resume(returning: CommandResult(status: 0, output: "round-trip min/avg/max/stddev = 10.0/99.0/100.0/1.0 ms"))
        Command.pendingPing = nil
        for _ in 0..<300 {
            if Command.heldPingCompleted && selection.probeResults[nodes[0].id]?.latencyMilliseconds == 20 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(Command.heldPingCompleted && selection.probeResults[nodes[0].id]?.latencyMilliseconds == 20)
        precondition(selection.probeResults[nodes[1].id] == nil,
                     "A superseded probe must not publish its result after a newer selection")
        Command.directInterfaceAvailable = false

        SystemService.reset()
        SystemService.installedValue = true
        SystemService.runtimeStatusValue = "starting"
        let recoveryStore = makeStore("late-network-recovery")
        var recoveryState = old
        recoveryState.desiredOn = true
        recoveryState.subscription = first
        recoveryState.selectedNodeID = nodes[0].id
        try recoveryStore.save(recoveryState)
        let recovery = model(recoveryStore)
        recovery.autoFailoverEnabled = true
        try await Task.sleep(nanoseconds: 50_000_000)
        precondition(!recovery.isBusy && recovery.isConnecting && recovery.connectionStatusText == "Connecting…" && SystemService.actions.isEmpty,
                     "Opening the app during service startup must show background progress without competing with the controller")
        SystemService.runtimeStatusValue = "waiting for network"
        recovery.refresh()
        precondition(recovery.message == "Waiting for network…" && recovery.isConnecting && !recovery.isBusy)
        SystemService.runningValue = true
        SystemService.runtimeStatusValue = nil
        Command.tunnelDNSAvailable = true
        recovery.refresh()
        try await Task.sleep(nanoseconds: 50_000_000)
        precondition(recovery.isRunning && recovery.failureReport.isEmpty && SystemService.actions.isEmpty)

        SystemService.runningValue = false
        SystemService.runtimeStatusValue = "waiting to retry"
        SystemService.rejectRestart = true
        Command.tunnelDNSRequests = 0
        Command.holdNextContext = true
        recovery.refresh()
        try await Task.sleep(nanoseconds: 10_000_000)
        try await wait(recovery)
        precondition(!recovery.failureReport.isEmpty && recovery.state.desiredOn && recovery.isConnecting && recovery.connectionStatusText == "Waiting to retry automatically…",
                     "An unsuccessful attempt must keep background retry progress visible")
        precondition(SystemService.actions.isEmpty && Command.tunnelDNSRequests == 0,
                     "The app must leave current-node retries to the controller")
        precondition(Command.pendingContext != nil && !recovery.isBusy,
                     "Collecting failure context must not keep the UI blocked")
        Command.pendingContext?.resume(returning: CommandResult(status: 1, output: ""))
        Command.pendingContext = nil
        SystemService.runningValue = true
        SystemService.runtimeStatusValue = nil
        recovery.refresh()
        try await Task.sleep(nanoseconds: 50_000_000)
        precondition(recovery.failureReport.isEmpty && recovery.message == "Connection restored on the current node.",
                     "Confirmed controller recovery must clear the old automatic-recovery error")
        recovery.failureReport = "Unrelated settings error"
        SystemService.runningValue = false
        SystemService.runtimeStatusValue = "starting"
        recovery.refresh()
        SystemService.runningValue = true
        SystemService.runtimeStatusValue = nil
        recovery.refresh()
        try await Task.sleep(nanoseconds: 50_000_000)
        precondition(recovery.failureReport == "Unrelated settings error")
        SystemService.runningValue = false
        SystemService.runtimeStatusValue = "waiting to retry"
        for status in ["recovering", "waiting for direct DNS", "waiting for VPN DNS", "waiting for network"] {
            SystemService.runtimeStatusValue = status
            recovery.refresh()
            try await Task.sleep(nanoseconds: 50_000_000)
            precondition(!recovery.isBusy && SystemService.actions.isEmpty,
                         "Controller recovery and DNS degradation must not trigger app restarts or failover")
        }
        precondition(recovery.message == "Waiting for network…")
        SystemService.pendingStartStatus = "waiting for network"
        recovery.run("on")
        try await wait(recovery)
        precondition(recovery.state.desiredOn && recovery.failureReport.isEmpty && recovery.message == "Waiting for network…",
                     "A manual on request accepted for background startup must not show a configuration-rejection error")
        SystemService.pendingStartStatus = nil
        recovery.run("off")
        try await wait(recovery)
        let turnedOff = try recoveryStore.load()
        precondition(!turnedOff.desiredOn && !recovery.isRunning && !recovery.isConnecting && recovery.connectionStatusText == "Disconnected")
        precondition(SystemService.actions == ["on", "off"])
        recovery.autoFailoverEnabled = false

        SystemService.reset()
        SystemService.installedValue = true
        SystemService.runningValue = true
        let offlineStore = makeStore("no-physical-interface")
        var offlineState = recoveryState
        offlineState.subscription = subscription + second.replacingOccurrences(of: "second.example", with: "third.example")
        try offlineStore.save(offlineState)
        let offline = model(offlineStore)
        try await Task.sleep(nanoseconds: 50_000_000)
        let beforeOffline = AppLogger.shared.contents().count
        offline.autoFailoverEnabled = true
        SystemService.runningValue = false
        SystemService.runtimeStatusValue = "waiting to retry"
        offline.refresh()
        try await Task.sleep(nanoseconds: 10_000_000)
        try await wait(offline)
        let offlineLog = AppLogger.shared.contents().dropFirst(beforeOffline)
        precondition(offlineLog.split(separator: "\n").filter { $0.hasPrefix("failover candidate ") }.count == 1,
                     "A missing physical interface applies to every alternate server")
        precondition(offline.failureReport.contains("physical IPv4 interface") && SystemService.deployments == 0)
        offline.autoFailoverEnabled = false

        SystemService.reset()
        SystemService.installedValue = true
        SystemService.runningValue = true
        let failoverStore = makeStore("controller-owned-retry")
        var failoverState = recoveryState
        failoverState.subscription = subscription
        try failoverStore.save(failoverState)
        let failover = model(failoverStore)
        try await Task.sleep(nanoseconds: 50_000_000)
        failover.autoFailoverEnabled = true
        Command.directInterfaceAvailable = true
        SystemService.runningValue = false
        SystemService.runtimeStatusValue = "waiting to retry"
        let switchKey = "automaticFailoverSwitchTimestamps"
        let now = Date().timeIntervalSince1970
        defaults.set([now - 200, now - 100, now], forKey: switchKey)
        let probesBeforeLimit = failover.probeResults
        failover.refresh()
        try await Task.sleep(nanoseconds: 20_000_000)
        precondition(failover.failureReport.contains("limit of three node switches"))
        precondition(!failover.isBusy && failover.probeResults == probesBeforeLimit && SystemService.deployments == 0)
        let limitReport = failover.failureReport
        failover.refresh()
        precondition(failover.failureReport == limitReport)

        // Reopening the app must use the persisted rolling window and discard expired switches.
        failover.autoFailoverEnabled = false
        defaults.set([now - 601, now - 100, now], forKey: switchKey)
        SystemService.runningValue = true
        SystemService.runtimeStatusValue = nil
        let eligibleFailover = model(failoverStore)
        try await Task.sleep(nanoseconds: 50_000_000)
        eligibleFailover.autoFailoverEnabled = true
        SystemService.runningValue = false
        SystemService.runtimeStatusValue = "waiting to retry"
        eligibleFailover.refresh()
        try await Task.sleep(nanoseconds: 10_000_000)
        try await wait(eligibleFailover)
        precondition(eligibleFailover.state.selectedNodeID == nodes[1].id && SystemService.deployments == 1)
        precondition(SystemService.actions == ["on"], "Failover may deploy another node but must not restart the current node")
        eligibleFailover.autoFailoverEnabled = false
        defaults.removeObject(forKey: switchKey)

        Command.tcpAvailable = true
        Command.pingDelay = 1
        let fallback = await NodeProbe.measure(nodes[0], timeout: 0.3)
        precondition(fallback.method == .tcp && fallback.isReachable,
                     "A silent ICMP endpoint must leave time for a TCP probe within the same deadline")
        Command.tcpAvailable = false
        Command.pingDelay = 0
        Command.directInterfaceAvailable = false

        SystemService.reset()
        SystemService.installedValue = true
        SystemService.runtimeStatusValue = "stopped"
        let backgroundStore = makeStore("manual-failure-background-success")
        var backgroundState = recoveryState
        backgroundState.desiredOn = false
        try backgroundStore.save(backgroundState)
        let background = model(backgroundStore)
        SystemService.rejectStart = true
        background.run("on")
        try await wait(background)
        precondition(background.state.desiredOn && background.isConnecting && !background.isBusy && !background.failureReport.isEmpty)
        precondition(background.connectionStatusText == "Waiting to retry automatically…")
        SystemService.runningValue = true
        SystemService.runtimeStatusValue = "running"
        background.refresh()
        precondition(!background.isConnecting && background.isRunning && background.failureReport.isEmpty,
                     "Later service success must replace a manual connection error with connected status")
        background.failureReport = "Unrelated settings error"
        SystemService.runningValue = false
        SystemService.runtimeStatusValue = "starting"
        background.refresh()
        SystemService.runningValue = true
        SystemService.runtimeStatusValue = "running"
        background.refresh()
        precondition(background.failureReport == "Unrelated settings error")

        SystemService.reset()
        SystemService.operationTimeout = 0.1
        Command.directInterfaceAvailable = true
        Command.pingDelay = 0.2
        let batchStore = makeStore("bounded-probe-batch")
        var batchState = old
        batchState.desiredOn = false
        batchState.subscription = (0..<7).map { first.replacingOccurrences(of: "first.example.invalid", with: "node-\($0).example.invalid") }.joined(separator: "\n")
        batchState.otherSubscriptions = [
            SavedSubscription(id: UUID(), name: nil, url: second, content: batchState.subscription + "\n" + second,
                              selectedNodeID: nodes[1].id, lastRefresh: nil, happCompatibility: false)
        ]
        try batchStore.save(batchState)
        let batch = model(batchStore)
        let batchStarted = Date()
        while batch.testingNodes && Date().timeIntervalSince(batchStarted) < 0.5 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(!batch.testingNodes && batch.probeResults.count == 4,
                     "A latency batch must stop queueing nodes after its shared deadline")
        batch.testAllNodes()
        precondition(batch.allNodeTestProgress?.total == 8, "A single batch must cover all profiles and deduplicate nodes")
        precondition(batch.allNodeTestProgress?.completed == 0 && batch.probeResults.isEmpty,
                     "A new measurement must replace cached latency with pending status immediately")
        batch.testAllNodes()
        precondition(batch.allNodeTestProgress?.total == 8)
        for _ in 0..<300 {
            if !batch.testingNodes { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(batch.allNodeTestProgress == nil && batch.probeResults.count == 8,
                     "Every server must get a result even after the foreground time budget is exhausted")
        precondition(batch.probeResults[nodes[1].id]?.latencyMilliseconds == 20 && !batch.state.desiredOn)
        Command.pingDelay = 0
        SystemService.reset()
        SystemService.installedValue = true
        SystemService.runningValue = true
        SystemService.currentVersionValue = "12"
        SystemService.holdNextInstall = true
        let upgradeStore = makeStore("streaming-logger-upgrade")
        var beforeUpgrade = old
        beforeUpgrade.desiredOn = true
        try upgradeStore.save(beforeUpgrade)
        let upgrade = model(upgradeStore)
        upgrade.refresh()
        try await Task.sleep(nanoseconds: 50_000_000)
        precondition(upgrade.needsUpgrade && upgrade.isBusy && upgrade.isUpdatingComponent && SystemService.installs == 1)
        precondition(Command.tunnelDNSRequests == 0 && SystemService.actions.isEmpty && SystemService.deployments == 0,
                     "The INFO-incompatible component must be updated before health checks or configuration reconciliation")
        upgrade.repair()
        precondition(SystemService.installs == 1, "Another component operation must not duplicate an active installation")
        SystemService.pendingInstall?.resume()
        SystemService.pendingInstall = nil
        try await wait(upgrade)
        let afterUpgrade = try upgradeStore.load()
        precondition(!upgrade.needsUpgrade && !upgrade.isUpdatingComponent && SystemService.currentVersionValue == SystemService.version && SystemService.installs == 1)
        precondition(afterUpgrade.subscription == beforeUpgrade.subscription && afterUpgrade.selectedNodeID == beforeUpgrade.selectedNodeID && afterUpgrade.desiredOn,
                     "Updating the logger must retain the subscription, selected node and desired connection")
        SystemService.currentVersionValue = "13"
        upgrade.refresh()
        upgrade.run("restart")
        try await wait(upgrade)
        precondition(!upgrade.needsUpgrade && SystemService.installs == 2 && SystemService.actions == ["on"] && SystemService.runningValue,
                     "A manual connection must install stopped through the coordinator, save settings, then connect the compatible component")

        SystemService.reset()
        SystemService.installedValue = true
        SystemService.currentVersionValue = "12"
        SystemService.cancelInstall = true
        let cancelledUpgradeStore = makeStore("cancelled-startup-upgrade")
        try cancelledUpgradeStore.save(old)
        let cancelledUpgrade = model(cancelledUpgradeStore)
        try await wait(cancelledUpgrade)
        precondition(cancelledUpgrade.needsUpgrade && !cancelledUpgrade.isUpdatingComponent && !cancelledUpgrade.failureReport.isEmpty)
        for _ in 0..<3 { cancelledUpgrade.refresh() }
        try await Task.sleep(nanoseconds: 50_000_000)
        precondition(SystemService.installs == 1 && SystemService.currentVersionValue == "12",
                     "Cancellation must wait for the next launch without another automatic administrator prompt")
        let preservedAfterCancellation = try cancelledUpgradeStore.load()
        precondition(preservedAfterCancellation.subscription == old.subscription && preservedAfterCancellation.selectedNodeID == old.selectedNodeID)
        let cancelledRelaunch = model(cancelledUpgradeStore)
        try await wait(cancelledRelaunch)
        precondition(cancelledRelaunch.needsUpgrade && SystemService.installs == 2,
                     "A failed upgrade must automatically request administrator authorization on the next launch")
        SystemService.cancelInstall = false
        let successfulRelaunch = model(cancelledUpgradeStore)
        try await wait(successfulRelaunch)
        precondition(!successfulRelaunch.needsUpgrade && !successfulRelaunch.isUpdatingComponent && SystemService.installs == 3)
        precondition(!SystemService.runningValue, "Updating an off-state installation must not connect the VPN")

        SystemService.reset()
        SystemService.installedValue = true
        let compatibleStore = makeStore("compatible-startup")
        try compatibleStore.save(old)
        let compatible = model(compatibleStore)
        try await Task.sleep(nanoseconds: 50_000_000)
        precondition(!compatible.needsUpgrade && !compatible.isUpdatingComponent && SystemService.installs == 0,
                     "A compatible component must not prompt for administrator authorization")

        SystemService.currentVersionValue = "12"
        let unreadableStore = makeStore("unreadable-startup")
        try FileManager.default.createDirectory(at: unreadableStore.directory, withIntermediateDirectories: true)
        try Data("invalid settings".utf8).write(to: unreadableStore.file)
        let unreadable = model(unreadableStore)
        try await Task.sleep(nanoseconds: 50_000_000)
        precondition(unreadable.needsUpgrade && !unreadable.isUpdatingComponent && SystemService.installs == 0,
                     "Unreadable settings must not trigger replacement with an empty component configuration")

        try await verifyAutomaticSubscriptionRefresh(root: root, first: first, second: second)
        print("first run: setup, serialization, cancellation retry, node preservation and automatic component upgrades passed")
    }

    @MainActor
    private static func verifyAutomaticSubscriptionRefresh(root: URL, first: String, second: String) async throws {
        let defaultsName = "matveev-refresh-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let store = StateStore(directory: root.appendingPathComponent("scheduled-refresh"), legacyDirectory: root.appendingPathComponent("none"), runtimeHashFile: root.appendingPathComponent("no-runtime"))
        let firstID = try Subscription.nodes(first)[0].id
        let secondID = try Subscription.nodes(second)[0].id
        let inactive = SavedSubscription(id: UUID(), name: nil, url: "https://inactive.example.invalid/feed",
                                         content: first, selectedNodeID: firstID, lastRefresh: nil, happCompatibility: true)
        let direct = SavedSubscription(id: UUID(), name: nil, url: second, content: second,
                                       selectedNodeID: secondID, lastRefresh: nil, happCompatibility: false)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var now = start
        var state = SavedState()
        state.subscription = first
        state.subscriptionURL = "https://active.example.invalid/feed"
        state.selectedNodeID = firstID
        state.lastRefresh = start
        state.otherSubscriptions = [inactive, direct]
        state.desiredOn = true
        try store.save(state)
        SystemService.reset()
        SystemService.installedValue = true
        SystemService.runningValue = true
        let controller = VPNController(store: store, defaults: defaults, subscriptionClock: { now })
        let activeID = controller.activeSubscription!.id
        precondition(controller.subscriptionRefreshInterval == .everySixHours)

        var activeResponse = first
        var requests: [String] = []
        var holdInactive = false
        var holdActive = false
        var pending: CheckedContinuation<Data, Error>?
        SubscriptionFetcher.onFetch = { url, client, deviceID in
            requests.append(url.absoluteString)
            if url.absoluteString == inactive.url {
                precondition(client == .happ && deviceID != nil)
                if holdInactive { return try await withCheckedThrowingContinuation { pending = $0 } }
                return Data((second + "\n" + first).utf8)
            }
            precondition(url.absoluteString == state.subscriptionURL)
            if holdActive { return try await withCheckedThrowingContinuation { pending = $0 } }
            return Data(activeResponse.utf8)
        }
        defer { SubscriptionFetcher.onFetch = nil }

        func waitUntil(_ condition: () -> Bool) async throws {
            for _ in 0..<300 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            preconditionFailure("Subscription update did not reach the expected state")
        }

        controller.refreshSubscriptionsIfNeeded()
        try await waitUntil { controller.state.otherSubscriptions?.first?.lastRefresh == start }
        precondition(requests == [inactive.url] && SystemService.deployments == 0)
        let savedInactive = try store.load().otherSubscriptions?.first
        precondition(savedInactive?.selectedNodeID == firstID && savedInactive?.content.contains(second) == true)

        now = start.addingTimeInterval(6 * 3_600)
        activeResponse = second
        controller.refreshSubscriptionsIfNeeded()
        try await waitUntil { controller.state.otherSubscriptions?.first?.lastRefresh == now }
        precondition(controller.subscriptionRefreshIssues[activeID] == .serverMissing && controller.state.subscription == first)
        precondition(controller.state.lastRefresh == start && controller.state.desiredOn && SystemService.deployments == 0)

        precondition(controller.listedNodes(for: controller.activeSubscription!).map(\.id) == [secondID])
        controller.selectNode(secondID, in: activeID)
        try await waitUntil { !controller.isBusy }
        precondition(!controller.isAddingSubscription && controller.state.selectedNodeID == secondID && controller.state.desiredOn)
        precondition(controller.subscriptionRefreshIssues[activeID] == nil && SystemService.deployments == 1)

        now = now.addingTimeInterval(6 * 3_600)
        activeResponse = "Invalid subscription"
        holdInactive = true
        controller.refreshSubscriptionsIfNeeded()
        try await waitUntil { pending != nil }
        precondition(controller.subscriptionRefreshIssues[activeID] == .failed)
        controller.removeSubscription(inactive.id)
        try await waitUntil { !controller.isBusy }
        pending?.resume(returning: Data(first.utf8))
        pending = nil
        try await Task.sleep(nanoseconds: 25_000_000)
        let afterLateResponse = try store.load()
        precondition(afterLateResponse.otherSubscriptions?.map(\.id) == [direct.id],
                     "A provider response must not restore an inactive profile removed while it was loading")

        activeResponse = first + "\n" + second.replacingOccurrences(of: "#Second", with: "#Renamed")
        holdActive = true
        now = now.addingTimeInterval(15 * 60)
        controller.refreshSubscriptionsIfNeeded()
        try await waitUntil { pending != nil }
        controller.setSubscriptionRefreshInterval(.off)
        pending?.resume(returning: Data(activeResponse.utf8))
        pending = nil
        try await Task.sleep(nanoseconds: 25_000_000)
        let requestCount = requests.count
        now = now.addingTimeInterval(24 * 3_600)
        controller.refreshSubscriptionsIfNeeded()
        precondition(controller.state.subscription == second + "\n" && requests.count == requestCount)
        precondition(defaults.integer(forKey: "subscriptionRefreshHours") == 0)

        holdActive = false
        controller.setSubscriptionRefreshInterval(.hourly)
        try await waitUntil { controller.state.lastRefresh == now }
        precondition(controller.state.subscription.contains(first) && controller.state.selectedNodeID == secondID)
        precondition(SystemService.deployments == 1, "Reordering or renaming servers must not reload the selected connection")

        now = now.addingTimeInterval(3_600)
        activeResponse = activeResponse.replacingOccurrences(of: "22222222-2222-2222-2222-222222222222",
                                                            with: "33333333-3333-3333-3333-333333333333")
        let rotatedID = try Subscription.nodes(activeResponse)[1].id
        controller.refreshSubscriptionsIfNeeded()
        try await waitUntil { controller.state.lastRefresh == now && !controller.isBusy }
        precondition(controller.state.selectedNodeID == rotatedID && controller.state.desiredOn && SystemService.runningValue)
        precondition(SystemService.deployments == 2, "Updated credentials for the matched server must be deployed")
        print("subscriptions: scheduled refresh, missing server recovery, failures, stale responses, and cancellation passed")
    }
}
