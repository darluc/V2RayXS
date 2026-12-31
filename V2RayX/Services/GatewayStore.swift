import Foundation
import AppKit
import Combine

// Keep high-frequency changes local to views that actually display them.
@MainActor final class RuntimeStatus: ObservableObject {
    @Published var isCoreRunning = false
    @Published var tunStatusSummary = "tun: inactive"
}

@MainActor final class ProviderActivity: ObservableObject {
    @Published var isRefreshingSubscriptions = false
    @Published var isProbingLatency = false
}

@MainActor final class CoreDiagnostics: ObservableObject {
    @Published var checkingCore = false
    @Published var coreUpdateStatus = "Checks GitHub for stable releases at launch."
    @Published var helperHealthy = false
    @Published var helperStatusMessage = ""
}

@MainActor final class BannerState: ObservableObject {
    @Published var message: (text: String, isError: Bool)?
}

@MainActor final class ConfigPreview: ObservableObject {
    @Published var json = "{}"
}

// Serializing requests bounds peak memory during rapid target changes. A cancelled
// request waiting for the actor skips compilation entirely.
private actor ConfigCompiler {
    struct Plan {
        let state: AppStateV2
        let tunName: String?
        let preview: CompiledConfig

        func runtimeData(for name: String?) -> Data {
            if name == tunName { return preview.configData }
            return ConfigCompiler.compile(state, tunName: name).configData
        }
    }

    private static func compile(_ state: AppStateV2, tunName: String?) -> CompiledConfig {
        let runner = XrayCoreRunner.shared()
        return ConfigBuilder.compile(state: state, logDirPath: runner.logDirectoryPath, allocatedTunName: tunName) {
            runner.normalizeRuntimeOutbound($0 as? [AnyHashable: Any] ?? [:])
        }
    }

    func prepare(_ state: AppStateV2) -> Plan? {
        guard !Task.isCancelled else { return nil }
        let native = state.settings.proxyMode == .tun && state.settings.useNativeXrayTun
        let name = native && XrayCoreRunner.shared().coreSupportsNativeTun() ? XrayCoreRunner.shared().availableUtunName() : nil
        return Plan(state: state, tunName: name, preview: Self.compile(state, tunName: name))
    }

    nonisolated func validate(_ data: Data) async -> (ok: Bool, output: String) {
        var output: NSString?
        let ok = XrayCoreRunner.shared().testConfigurationData(data, output: &output)
        return (ok, (output as String?) ?? "")
    }
}

@MainActor
final class GatewayStore: ObservableObject {
    @Published var state: AppStateV2 {
        didSet {
            if oldValue.providers != state.providers || oldValue.routingGroups != state.routingGroups {
                memberCache.removeAll(keepingCapacity: true)
            }
            if !terminating { writer.save(state, to: stateURL) }
        }
    }

    let runtime = RuntimeStatus()
    let activity = ProviderActivity()
    let diagnostics = CoreDiagnostics()
    let banner = BannerState()
    let preview = ConfigPreview()
    private(set) var coreVersionLine = ""
    private(set) var coreSupportsNativeTun = false
    private var pendingCoreVersion: String?
    @Published var availablePacFiles = ["pac.js"]

    let runner = XrayCoreRunner.shared()
    struct MemberSummary {
        let count: Int
        let sample: [ProxyNode]
    }
    private var memberCache: [UUID: MemberSummary] = [:]
    private let compiler = ConfigCompiler()
    private var runtimeTask: Task<Void, Never>?
    private var previewRevision = 0
    private var previewTask: Task<Void, Never>?
    private var terminating = false
    private let writer = StateWriter()
    private let stateURL: URL

    init(customStateURL: URL? = nil) {
        if let customStateURL = customStateURL {
            try? FileManager.default.createDirectory(at: customStateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            self.stateURL = customStateURL
        } else if let argIdx = ProcessInfo.processInfo.arguments.firstIndex(of: "--state-path"),
                  argIdx + 1 < ProcessInfo.processInfo.arguments.count {
            let cliURL = URL(fileURLWithPath: ProcessInfo.processInfo.arguments[argIdx + 1])
            try? FileManager.default.createDirectory(at: cliURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            self.stateURL = cliURL
        } else {
            let appSupport = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/V2RayXS", isDirectory: true)
            try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
            self.stateURL = appSupport.appendingPathComponent("state_v2.json")
        }

        if let data = try? Data(contentsOf: stateURL),
           let decoded = try? JSONDecoder().decode(AppStateV2.self, from: data) {
            self.state = decoded
        } else if let migrated = V1Migrator.migrateIfNeeded() {
            self.state = migrated
            writer.save(state, to: stateURL, immediately: true)
        } else {
            self.state = AppStateV2.emptyDefault()
            writer.save(state, to: stateURL, immediately: true)
        }

        if let update = CoreUpdater.installed(newerThan: runner.coreSemanticVersion()) {
            runner.verifiedUpdatePath = update.executable
        }
        wireRunnerCallbacks()
        coreVersionLine = runner.coreVersionLine()
        coreSupportsNativeTun = runner.coreSupportsNativeTun()
    }

    // MARK: - Startup & Shutdown

    func start() {
        runner.startLocalWebServer()
        runner.probeTunStatus()
        refreshDiagnostics()

        let hasAutoSubs = state.providers.contains { $0.kind == .subscription && $0.isEnabled && $0.autoUpdateOnLaunch }
        if hasAutoSubs {
            Task {
                await refreshAllSubscriptions()
                applyAutomationTargetOrRestore()
            }
        } else {
            applyAutomationTargetOrRestore()
        }
    }

    func checkCoreUpdate() {
        guard !terminating, !diagnostics.checkingCore else { return }
        diagnostics.checkingCore = true
        diagnostics.coreUpdateStatus = "Checking XTLS/Xray-core…"
        let current = pendingCoreVersion ?? runner.coreSemanticVersion()
        Task {
            defer { diagnostics.checkingCore = false }
            do {
                let update = try await CoreUpdater.check(current: current) {
                    let plan = await self.compiler.prepare(self.state)
                    return plan?.preview.configData ?? Data()
                }
                if let update {
                    pendingCoreVersion = update.version
                }
                if let pending = pendingCoreVersion {
                    diagnostics.coreUpdateStatus = "Xray \(pending) verified. Restart V2RayXS to activate it."
                    showBanner(diagnostics.coreUpdateStatus, isError: false)
                } else {
                    diagnostics.coreUpdateStatus = "Xray \(current) is up to date."
                }
            } catch {
                diagnostics.coreUpdateStatus = error.localizedDescription
                if case CoreUpdater.Failure.incompatible = error {
                    let alert = NSAlert()
                    alert.messageText = "Xray update incompatible"
                    alert.informativeText = diagnostics.coreUpdateStatus
                    alert.runModal()
                }
            }
        }
    }

    func terminateCleanup() async {
        terminating = true
        runtimeTask?.cancel()
        previewTask?.cancel()
        writer.save(state, to: stateURL, immediately: true)
        await runner.performTerminationCleanup(withRestoreSystemProxy: state.settings.restoreSystemProxyOnStop)
        await writer.drain()
    }

    private func applyAutomationTargetOrRestore() {
        guard !terminating else { return }
        defer { checkCoreUpdate() }
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--automation-status"), idx + 1 < args.count {
            state.settings.proxyEnabled = (args[idx + 1] != "off")
        }
        if let idx = args.firstIndex(of: "--automation-mode"), idx + 1 < args.count,
           let mode = ProxyModeChoice(rawValue: args[idx + 1]) {
            state.settings.proxyMode = mode
        }
        applyRuntime()
    }

    private func wireRunnerCallbacks() {
        runner.onCoreStateChanged = { [weak self] running in
            Task { @MainActor in
                self?.runtime.isCoreRunning = running
            }
        }
        runner.onUnexpectedCoreExit = { [weak self] code, message in
            Task { @MainActor in
                self?.showBanner("\(message) (exit \(code))", isError: true)
            }
        }
        runner.onHelperFailure = { [weak self] message in
            Task { @MainActor in
                self?.showBanner(message, isError: true)
                self?.refreshDiagnostics()
            }
        }
        runner.onTunStatusChanged = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let summary = self.runner.tunStatusSummary()
                if summary != self.runtime.tunStatusSummary { self.runtime.tunStatusSummary = summary }
            }
        }
    }

    // MARK: - Runtime Application

    func applyRuntime() {
        guard !terminating else { return }
        normalizePrimaryTarget()
        runtimeTask?.cancel()
        previewTask?.cancel()
        previewRevision &+= 1
        runtimeTask = Task { [state, revision = previewRevision] in
            if state.settings.proxyEnabled {
                do { try await Task.sleep(nanoseconds: 75_000_000) } catch { return }
            }
            guard let plan = await compiler.prepare(state), !Task.isCancelled else { return }
            let settings = state.settings
            if revision == previewRevision { preview.json = plan.preview.prettyJSON }
            runner.updateWebServer(withSocksPort: settings.socksPort, httpPort: settings.httpPort,
                                   pacFileName: settings.selectedPacFileName,
                                   previewConfigData: plan.preview.configData)
            runner.applyRuntime(withEnabled: settings.proxyEnabled, mode: settings.proxyMode.vxMode,
                                useNativeXrayTun: settings.useNativeXrayTun,
                                restoreSystemProxy: settings.restoreSystemProxyOnStop,
                                socksPort: settings.socksPort, httpPort: settings.httpPort,
                                logLevel: settings.logLevel, serverHostsForTunSync: plan.preview.serverHosts,
                                configDataProvider: plan.runtimeData(for:))
        }
    }

    func rebuildPreviewOnly() {
        guard !terminating else { return }
        previewTask?.cancel()
        previewRevision &+= 1
        previewTask = Task { [state] in
            guard let plan = await compiler.prepare(state), !Task.isCancelled else { return }
            preview.json = plan.preview.prettyJSON
        }
    }

    func validateCurrentConfig() async -> (ok: Bool, output: String) {
        guard let plan = await compiler.prepare(state) else { return (false, "Cancelled") }
        return await compiler.validate(plan.preview.configData)
    }

    // Persisted groups only. The editor resolves its unsaved inputs separately.
    // Keep just the displayed sample, not a full node array for every group.
    func memberSummary(for group: RoutingGroup) -> MemberSummary {
        if let cached = memberCache[group.id] { return cached }
        let nodes = state.resolveMembers(for: group)
        let summary = MemberSummary(count: nodes.count, sample: Array(nodes.prefix(12)))
        memberCache[group.id] = summary
        return summary
    }

    private func normalizePrimaryTarget() {
        if let primary = state.settings.primaryTarget {
            switch primary {
            case .node(let id):
                if state.node(by: id) != nil { return }
            case .group(let id):
                if state.group(by: id) != nil { return }
            }
        }
        if let firstGroup = state.routingGroups.first {
            state.settings.primaryTarget = .group(firstGroup.id)
        } else if let firstNode = state.allNodes().first {
            state.settings.primaryTarget = .node(firstNode.id)
        } else {
            state.settings.primaryTarget = nil
        }
    }

    // MARK: - Quick Actions

    func toggleCoreEnabled() {
        state.settings.proxyEnabled.toggle()
        applyRuntime()
    }

    func setProxyMode(_ mode: ProxyModeChoice) {
        guard state.settings.proxyMode != mode else { return }
        state.settings.proxyMode = mode
        applyRuntime()
    }

    func selectPrimaryTarget(_ target: PrimaryTargetSelection) {
        guard state.settings.primaryTarget != target else { return }
        state.settings.primaryTarget = target
        applyRuntime()
    }

    func selectRoutingProfile(_ profileID: UUID) {
        guard state.settings.activeRoutingProfileID != profileID else { return }
        state.settings.activeRoutingProfileID = profileID
        applyRuntime()
    }

    func setThemeMode(_ mode: AppThemeMode) {
        state.settings.themeMode = mode
        applyAppearance()
    }

    func applyAppearance() {
        switch state.settings.themeMode {
        case .system:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func copyShellExportCommand() {
        let cmd = "export http_proxy=\"http://127.0.0.1:\(state.settings.httpPort)\"; export HTTP_PROXY=\"http://127.0.0.1:\(state.settings.httpPort)\"; export https_proxy=\"http://127.0.0.1:\(state.settings.httpPort)\"; export HTTPS_PROXY=\"http://127.0.0.1:\(state.settings.httpPort)\"; export all_proxy=\"socks5://127.0.0.1:\(state.settings.socksPort)\""
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        showBanner("Copied shell proxy export command.", isError: false)
    }

    // MARK: - Providers & Nodes CRUD

    func addProvider(_ provider: Provider) {
        state.providers.append(provider)
        rebuildPreviewOnly()
    }

    func updateProvider(_ provider: Provider) {
        guard let idx = state.providers.firstIndex(where: { $0.id == provider.id }) else { return }
        state.providers[idx] = provider
        if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
    }

    func deleteProvider(id: UUID) {
        state.providers.removeAll { $0.id == id }
        normalizePrimaryTarget()
        if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
    }

    func upsertNode(_ node: ProxyNode, inProviderID providerID: UUID) {
        guard let pIdx = state.providers.firstIndex(where: { $0.id == providerID }) else { return }
        if let nIdx = state.providers[pIdx].nodes.firstIndex(where: { $0.id == node.id }) {
            state.providers[pIdx].nodes[nIdx] = node
        } else {
            state.providers[pIdx].nodes.append(node)
        }
        if state.settings.primaryTarget == nil {
            state.settings.primaryTarget = .node(node.id)
        }
        if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
    }

    func duplicateNode(_ node: ProxyNode, inProviderID providerID: UUID) {
        guard let pIdx = state.providers.firstIndex(where: { $0.id == providerID }) else { return }
        var copy = node
        copy.id = UUID()
        copy.name = "\(node.name) Copy"
        state.providers[pIdx].nodes.append(copy)
        rebuildPreviewOnly()
    }

    func deleteNode(id: UUID, fromProviderID providerID: UUID) {
        guard let pIdx = state.providers.firstIndex(where: { $0.id == providerID }) else { return }
        state.providers[pIdx].nodes.removeAll { $0.id == id }
        if case .node(let activeID) = state.settings.primaryTarget, activeID == id {
            normalizePrimaryTarget()
        }
        if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
    }

    func importNodes(from text: String, intoProviderID providerID: UUID? = nil) -> Int {
        let result = NodeLinkImporter.parseAnyInput(text)
        let targetID: UUID
        if let providerID = providerID, state.providers.contains(where: { $0.id == providerID }) {
            targetID = providerID
        } else if let manual = state.providers.first(where: { $0.kind == .manual }) {
            targetID = manual.id
        } else {
            let created = Provider(name: "Local Nodes", kind: .manual, nodes: [])
            state.providers.insert(created, at: 0)
            targetID = created.id
        }

        if let pIdx = state.providers.firstIndex(where: { $0.id == targetID }) {
            state.providers[pIdx].nodes.append(contentsOf: result.nodes)
        }
        if !result.rules.isEmpty {
            state.routingProfiles.append(contentsOf: result.rules)
        }
        if !result.nodes.isEmpty || !result.rules.isEmpty {
            showBanner("Imported \(result.nodes.count) node(s) and \(result.rules.count) routing profile(s).", isError: false)
            if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
        } else {
            showBanner(result.warnings.first ?? "No valid nodes or links found.", isError: true)
        }
        return result.nodes.count
    }

    func refreshSubscription(providerID: UUID) async {
        guard let idx = state.providers.firstIndex(where: { $0.id == providerID }) else { return }
        let provider = state.providers[idx]
        guard provider.kind == .subscription, !activity.isRefreshingSubscriptions else { return }

        activity.isRefreshingSubscriptions = true
        let outcome = await SubscriptionService.fetch(provider: provider)
        activity.isRefreshingSubscriptions = false

        if let currentIdx = state.providers.firstIndex(where: { $0.id == providerID }),
           state.providers[currentIdx].subscriptionURL == provider.subscriptionURL {
            if let err = outcome.errorMessage {
                state.providers[currentIdx].lastUpdateError = err
                showBanner("\(provider.name): \(err)", isError: true)
            } else {
                var updated = state.providers[currentIdx]
                updated.nodes = outcome.nodes
                updated.updatedAt = Date()
                updated.lastUpdateError = nil
                state.providers[currentIdx] = updated
                showBanner("Updated \(provider.name) (\(outcome.nodes.count) nodes).", isError: false)
            }
        }
        if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
    }

    func refreshAllSubscriptions() async {
        let targets = state.providers.filter { $0.kind == .subscription && $0.isEnabled }
        guard !targets.isEmpty, !activity.isRefreshingSubscriptions else { return }
        activity.isRefreshingSubscriptions = true
        var updatedCount = 0
        var errorCount = 0

        var outcomes: [SubscriptionService.UpdateOutcome] = []
        await withTaskGroup(of: SubscriptionService.UpdateOutcome.self) { group in
            for provider in targets {
                group.addTask {
                    await SubscriptionService.fetch(provider: provider)
                }
            }
            for await outcome in group { outcomes.append(outcome) }
        }
        var providers = state.providers
        for outcome in outcomes {
            guard let idx = providers.firstIndex(where: { $0.id == outcome.providerID }),
                  providers[idx].subscriptionURL == targets.first(where: { $0.id == outcome.providerID })?.subscriptionURL else { continue }
            providers[idx].lastUpdateError = outcome.errorMessage
            if outcome.errorMessage != nil {
                errorCount += 1
            } else {
                providers[idx].nodes = outcome.nodes
                providers[idx].updatedAt = Date()
                updatedCount += 1
            }
        }
        state.providers = providers
        activity.isRefreshingSubscriptions = false
        showBanner("Refreshed \(updatedCount) subscription(s)\(errorCount > 0 ? ", \(errorCount) failed" : "").", isError: errorCount > 0 && updatedCount == 0)
        if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
    }

    // MARK: - Latency Probe

    func probeAllNodes() async {
        await probe(state.allNodes(), providerID: nil)
    }

    func probeProvider(_ providerID: UUID) async {
        guard let provider = state.providers.first(where: { $0.id == providerID }) else { return }
        await probe(provider.nodes, providerID: providerID)
    }

    private func probe(_ nodes: [ProxyNode], providerID: UUID?) async {
        guard !activity.isProbingLatency, !nodes.isEmpty else { return }
        activity.isProbingLatency = true
        defer { activity.isProbingLatency = false }
        let results = await LatencyProbeService.probeAll(nodes: nodes)
        // Merge into the latest state, not the snapshot from before the network wait.
        var updated = state
        if updated.mergeLatencies(results, providerID: providerID) { state = updated }
    }

    // MARK: - Routing

    func upsertGroup(_ group: RoutingGroup) {
        if let idx = state.routingGroups.firstIndex(where: { $0.id == group.id }) {
            state.routingGroups[idx] = group
        } else {
            state.routingGroups.append(group)
        }
        if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
    }

    func deleteGroup(id: UUID) {
        state.routingGroups.removeAll { $0.id == id }
        if case .group(let activeID) = state.settings.primaryTarget, activeID == id {
            normalizePrimaryTarget()
        }
        if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
    }

    func upsertRoutingProfile(_ profile: RoutingProfile) {
        if let idx = state.routingProfiles.firstIndex(where: { $0.id == profile.id }) {
            state.routingProfiles[idx] = profile
        } else {
            state.routingProfiles.append(profile)
        }
        if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
    }

    func deleteRoutingProfile(id: UUID) {
        state.routingProfiles.removeAll { $0.id == id && !$0.isBuiltIn }
        if state.settings.activeRoutingProfileID == id {
            state.settings.activeRoutingProfileID = state.routingProfiles.first?.id ?? RoutingProfile.builtInBypassID
        }
        if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
    }

    // MARK: - Diagnostics & Backup

    func refreshDiagnostics() {
        Task {
            let (healthy, message, files) = await Task.detached(priority: .utility) {
                let runner = XrayCoreRunner.shared()
                var err: NSString?
                let ok = runner.isHelperHealthy(&err) && runner.helperVersionMatchesCurrent(&err)
                let message = ok ? "Helper installed (\(VERSION))" : ((err as String?) ?? "Helper needs installation")
                return (ok, message, runner.availablePacFiles())
            }.value
            diagnostics.helperHealthy = healthy
            diagnostics.helperStatusMessage = message
            if files != availablePacFiles { availablePacFiles = files }
        }
    }

    func exportBackupData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(state)
    }

    func importBackupData(_ data: Data) -> Bool {
        if let decoded = try? JSONDecoder().decode(AppStateV2.self, from: data) {
            state = decoded
            writer.save(state, to: stateURL, immediately: true)
            applyAppearance()
            applyRuntime()
            showBanner("Restored V2RayXS backup.", isError: false)
            return true
        }
        showBanner("Selected file is not a valid V2RayXS v2 backup.", isError: true)
        return false
    }

    // MARK: - Display Helpers

    func primaryTargetDisplayName() -> String {
        guard let primary = state.settings.primaryTarget else { return "None" }
        switch primary {
        case .group(let id):
            return state.group(by: id)?.displayHandle ?? "Group"
        case .node(let id):
            return state.node(by: id)?.name ?? "Node"
        }
    }

    func targetDisplayName(_ target: RoutingTarget) -> String {
        switch target {
        case .main: return "Main Target"
        case .direct: return "Direct"
        case .block: return "Block"
        case .group(let id): return state.group(by: id)?.displayHandle ?? "Group"
        case .node(let id): return state.node(by: id)?.name ?? "Node"
        }
    }

    func showBanner(_ message: String, isError: Bool) {
        banner.message = (message, isError)
    }
}
