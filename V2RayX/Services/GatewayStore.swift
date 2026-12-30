import Foundation
import AppKit
import Combine

@MainActor
final class GatewayStore: ObservableObject {
    @Published var state: AppStateV2 {
        didSet {
            scheduleSave()
        }
    }

    @Published var isCoreRunning: Bool = false
    @Published var coreVersionLine: String = ""
    @Published var coreSupportsNativeTun: Bool = false
    @Published private(set) var checkingCore = false
    @Published private(set) var coreUpdateStatus = "Checks GitHub for stable releases at launch."
    private var pendingCoreVersion: String?
    @Published var helperHealthy: Bool = false
    @Published var helperStatusMessage: String = ""
    @Published var tunStatusSummary: String = "tun: inactive"

    @Published var isRefreshingSubscriptions: Bool = false
    @Published var isProbingLatency: Bool = false
    @Published var lastBannerMessage: String?
    @Published var lastBannerIsError: Bool = false

    @Published var lastCompiledJSON: String = "{}"
    @Published var lastCompileWarnings: [String] = []
    @Published var availablePacFiles: [String] = ["pac.js"]

    let runner = XrayCoreRunner.shared()
    private var saveWorkItem: DispatchWorkItem?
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
            self.persistImmediately()
        } else {
            self.state = AppStateV2.emptyDefault()
            self.persistImmediately()
        }

        if let update = CoreUpdater.installed(newerThan: runner.coreSemanticVersion()) {
            runner.verifiedUpdatePath = update.executable
        }
        wireRunnerCallbacks()
        refreshDiagnostics()
        rebuildPreviewOnly()
    }

    // MARK: - Startup & Shutdown

    func start() {
        runner.startLocalWebServer()
        runner.updateWebServer(
            withSocksPort: state.settings.socksPort,
            httpPort: state.settings.httpPort,
            pacFileName: state.settings.selectedPacFileName,
            previewConfigData: lastCompiledJSON.data(using: .utf8)
        )
        availablePacFiles = runner.availablePacFiles()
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
        guard !checkingCore else { return }
        checkingCore = true
        coreUpdateStatus = "Checking XTLS/Xray-core…"
        let current = pendingCoreVersion ?? runner.coreSemanticVersion()
        Task {
            defer { checkingCore = false }
            do {
                let update = try await CoreUpdater.check(current: current) {
                    self.rebuildPreviewOnly()
                    return Data(self.lastCompiledJSON.utf8)
                }
                if let update {
                    pendingCoreVersion = update.version
                }
                if let pending = pendingCoreVersion {
                    coreUpdateStatus = "Xray \(pending) verified. Restart V2RayXS to activate it."
                    showBanner(coreUpdateStatus, isError: false)
                } else {
                    coreUpdateStatus = "Xray \(current) is up to date."
                }
            } catch {
                coreUpdateStatus = error.localizedDescription
                if case CoreUpdater.Failure.incompatible = error {
                    let alert = NSAlert()
                    alert.messageText = "Xray update incompatible"
                    alert.informativeText = coreUpdateStatus
                    alert.runModal()
                }
            }
        }
    }

    func terminateCleanup() {
        persistImmediately()
        runner.performTerminationCleanup(withRestoreSystemProxy: state.settings.restoreSystemProxyOnStop)
    }

    private func applyAutomationTargetOrRestore() {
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
                self?.isCoreRunning = running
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
                self?.tunStatusSummary = self?.runner.tunStatusSummary() ?? "tun: inactive"
            }
        }
    }

    // MARK: - Persistence

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.persistImmediately()
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    func persistImmediately() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(state)
            try data.write(to: stateURL, options: .atomic)
        } catch {
            NSLog("Failed to save state_v2.json: \(error)")
        }
    }

    // MARK: - Runtime Application

    func applyRuntime() {
        normalizePrimaryTarget()
        let snapshot = state
        let logDir = runner.logDirectoryPath

        let preview = ConfigBuilder.compile(
            state: snapshot,
            logDirPath: logDir,
            allocatedTunName: snapshot.settings.proxyMode == .tun && snapshot.settings.useNativeXrayTun ? runner.availableUtunName() : nil,
            normalizeOutbound: { [weak self] dict in
                self?.runner.normalizeRuntimeOutbound(dict as? [AnyHashable: Any] ?? [:]) ?? (dict.mutableCopy() as! NSMutableDictionary)
            }
        )
        lastCompiledJSON = preview.prettyJSON
        lastCompileWarnings = preview.warnings

        runner.updateWebServer(
            withSocksPort: snapshot.settings.socksPort,
            httpPort: snapshot.settings.httpPort,
            pacFileName: snapshot.settings.selectedPacFileName,
            previewConfigData: preview.prettyJSON.data(using: .utf8)
        )

        let enabled = snapshot.settings.proxyEnabled
        let mode = snapshot.settings.proxyMode
        let useNativeTun = snapshot.settings.useNativeXrayTun
        let restore = snapshot.settings.restoreSystemProxyOnStop
        let socksPort = snapshot.settings.socksPort
        let httpPort = snapshot.settings.httpPort
        let logLevel = snapshot.settings.logLevel
        let hosts = preview.serverHosts

        runner.applyRuntime(
            withEnabled: enabled,
            mode: mode.vxMode,
            useNativeXrayTun: useNativeTun,
            restoreSystemProxy: restore,
            socksPort: socksPort,
            httpPort: httpPort,
            logLevel: logLevel,
            serverHostsForTunSync: hosts,
            configDataProvider: { [weak self] allocatedTunName in
                guard let self = self else { return nil }
                let compiled = ConfigBuilder.compile(
                    state: snapshot,
                    logDirPath: logDir,
                    allocatedTunName: allocatedTunName,
                    normalizeOutbound: { dict in
                        self.runner.normalizeRuntimeOutbound(dict as? [AnyHashable: Any] ?? [:])
                    }
                )
                return compiled.configData
            }
        )
    }

    func rebuildPreviewOnly() {
        let compiled = ConfigBuilder.compile(
            state: state,
            logDirPath: runner.logDirectoryPath,
            allocatedTunName: state.settings.proxyMode == .tun && state.settings.useNativeXrayTun ? runner.availableUtunName() : nil,
            normalizeOutbound: { [weak self] dict in
                self?.runner.normalizeRuntimeOutbound(dict as? [AnyHashable: Any] ?? [:]) ?? (dict.mutableCopy() as! NSMutableDictionary)
            }
        )
        lastCompiledJSON = compiled.prettyJSON
        lastCompileWarnings = compiled.warnings
    }

    func validateCurrentConfig() -> (ok: Bool, output: String) {
        rebuildPreviewOnly()
        guard let data = lastCompiledJSON.data(using: .utf8) else {
            return (false, "Failed to encode generated config JSON.")
        }
        var output: NSString?
        let ok = runner.testConfigurationData(data, output: &output)
        return (ok, (output as String?) ?? "")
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
        state.settings.proxyMode = mode
        applyRuntime()
    }

    func selectPrimaryTarget(_ target: PrimaryTargetSelection) {
        state.settings.primaryTarget = target
        applyRuntime()
    }

    func selectRoutingProfile(_ profileID: UUID) {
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
        guard provider.kind == .subscription else { return }

        isRefreshingSubscriptions = true
        let outcome = await SubscriptionService.fetch(provider: provider)
        isRefreshingSubscriptions = false

        if let currentIdx = state.providers.firstIndex(where: { $0.id == providerID }) {
            if let err = outcome.errorMessage {
                state.providers[currentIdx].lastUpdateError = err
                showBanner("\(provider.name): \(err)", isError: true)
            } else {
                state.providers[currentIdx].nodes = outcome.nodes
                state.providers[currentIdx].updatedAt = Date()
                state.providers[currentIdx].lastUpdateError = nil
                showBanner("Updated \(provider.name) (\(outcome.nodes.count) nodes).", isError: false)
            }
        }
        if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
    }

    func refreshAllSubscriptions() async {
        let targets = state.providers.filter { $0.kind == .subscription && $0.isEnabled }
        guard !targets.isEmpty else { return }
        isRefreshingSubscriptions = true
        var updatedCount = 0
        var errorCount = 0

        await withTaskGroup(of: SubscriptionService.UpdateOutcome.self) { group in
            for provider in targets {
                group.addTask {
                    await SubscriptionService.fetch(provider: provider)
                }
            }
            for await outcome in group {
                if let idx = state.providers.firstIndex(where: { $0.id == outcome.providerID }) {
                    if let err = outcome.errorMessage {
                        state.providers[idx].lastUpdateError = err
                        errorCount += 1
                    } else {
                        state.providers[idx].nodes = outcome.nodes
                        state.providers[idx].updatedAt = Date()
                        state.providers[idx].lastUpdateError = nil
                        updatedCount += 1
                    }
                }
            }
        }
        isRefreshingSubscriptions = false
        showBanner("Refreshed \(updatedCount) subscription(s)\(errorCount > 0 ? ", \(errorCount) failed" : "").", isError: errorCount > 0 && updatedCount == 0)
        if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
    }

    // MARK: - Latency Probe

    func probeAllNodes() async {
        let nodes = state.allNodes().filter { !$0.isFullConfigFile }
        guard !nodes.isEmpty else { return }
        isProbingLatency = true
        let results = await LatencyProbeService.probeAll(nodes: nodes)
        for pIdx in state.providers.indices {
            for nIdx in state.providers[pIdx].nodes.indices {
                let id = state.providers[pIdx].nodes[nIdx].id
                if let entry = results[id] {
                    state.providers[pIdx].nodes[nIdx].latencyMs = entry
                }
            }
        }
        isProbingLatency = false
    }

    func probeProvider(_ providerID: UUID) async {
        guard let provider = state.providers.first(where: { $0.id == providerID }) else { return }
        isProbingLatency = true
        let results = await LatencyProbeService.probeAll(nodes: provider.nodes)
        if let pIdx = state.providers.firstIndex(where: { $0.id == providerID }) {
            for nIdx in state.providers[pIdx].nodes.indices {
                let id = state.providers[pIdx].nodes[nIdx].id
                if let entry = results[id] {
                    state.providers[pIdx].nodes[nIdx].latencyMs = entry
                }
            }
        }
        isProbingLatency = false
    }

    // MARK: - Routing Groups & Profiles CRUD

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
        coreVersionLine = runner.coreVersionLine()
        coreSupportsNativeTun = runner.coreSupportsNativeTun()
        var err: NSString?
        let healthy = runner.isHelperHealthy(&err)
        let matches = healthy && runner.helperVersionMatchesCurrent(&err)
        helperHealthy = healthy && matches
        helperStatusMessage = matches ? "Helper installed (\(VERSION))" : ((err as String?) ?? "Helper needs installation")
        tunStatusSummary = runner.tunStatusSummary()
        availablePacFiles = runner.availablePacFiles()
    }

    func exportBackupData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(state)
    }

    func importBackupData(_ data: Data) -> Bool {
        if let decoded = try? JSONDecoder().decode(AppStateV2.self, from: data) {
            state = decoded
            persistImmediately()
            applyAppearance()
            if state.settings.proxyEnabled { applyRuntime() } else { rebuildPreviewOnly() }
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
        lastBannerMessage = message
        lastBannerIsError = isError
    }

    func clearBanner() {
        lastBannerMessage = nil
    }
}
