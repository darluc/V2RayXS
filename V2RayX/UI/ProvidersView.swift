import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ProvidersView: View {
    @ObservedObject var store: GatewayStore
    @ObservedObject var activity: ProviderActivity

    @State private var selectedProviderID: UUID?
    @State private var nodeSearch: String = ""
    @State private var editingNode: ProxyNode?
    @State private var showNodeEditor: Bool = false
    @State private var showAddSubscriptionSheet: Bool = false
    @State private var showAddManualProviderSheet: Bool = false
    @State private var showImportLinksSheet: Bool = false

    @State private var newProviderName: String = ""
    @State private var newSubscriptionURL: String = ""
    @State private var importText: String = ""

    private var selectedProvider: Provider? {
        if let id = selectedProviderID, let found = store.state.providers.first(where: { $0.id == id }) {
            return found
        }
        return store.state.providers.first
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left Provider List
            VStack(spacing: 0) {
                HStack {
                    Text("Providers")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Menu {
                        Button("New Subscription Provider…") {
                            newProviderName = ""
                            newSubscriptionURL = ""
                            showAddSubscriptionSheet = true
                        }
                        Button("New Manual Provider…") {
                            newProviderName = ""
                            showAddManualProviderSheet = true
                        }
                        Divider()
                        Button("Import Links / Text…") {
                            importText = NSPasteboard.general.string(forType: .string) ?? ""
                            showImportLinksSheet = true
                        }
                        Button("Import JSON File…") {
                            openJSONFilePicker()
                        }
                        Button("Add Full Config File…") {
                            openFullConfigFilePicker()
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 24, height: 24)
                }
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 10)

                Divider().overlay(MagpiePalette.line)

                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(store.state.providers) { provider in
                            providerSidebarRow(provider)
                        }
                    }
                    .padding(10)
                }

                Divider().overlay(MagpiePalette.line)

                HStack {
                    Button {
                        Task { await store.refreshAllSubscriptions() }
                    } label: {
                        Label("Refresh All", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(MagpiePalette.fgSecondary)
                    .disabled(activity.isRefreshingSubscriptions)
                    Spacer()
                }
                .padding(10)
            }
            .frame(width: 235)
            .background(MagpiePalette.card)

            Divider().overlay(MagpiePalette.line)

            // Right Provider Detail & Nodes
            if let provider = selectedProvider {
                providerDetailView(provider)
            } else {
                VStack(spacing: 10) {
                    Text("No Provider Selected")
                        .font(.system(size: 15, weight: .semibold))
                    Button("Add Manual Provider") {
                        newProviderName = "Local Nodes"
                        showAddManualProviderSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MagpiePalette.accent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(MagpiePalette.bg)
            }
        }
        .onAppear {
            if selectedProviderID == nil {
                selectedProviderID = store.state.providers.first?.id
            }
        }
        .sheet(isPresented: $showNodeEditor) {
            if let provider = selectedProvider {
                NodeEditorSheet(
                    node: editingNode,
                    onSave: { saved in
                        store.upsertNode(saved, inProviderID: provider.id)
                        showNodeEditor = false
                    },
                    onCancel: {
                        showNodeEditor = false
                    }
                )
            }
        }
        .sheet(isPresented: $showAddSubscriptionSheet) {
            addSubscriptionSheet
        }
        .sheet(isPresented: $showAddManualProviderSheet) {
            addManualProviderSheet
        }
        .sheet(isPresented: $showImportLinksSheet) {
            importLinksSheet
        }
    }

    private func providerSidebarRow(_ provider: Provider) -> some View {
        let active = (selectedProvider?.id == provider.id)
        return Button {
            selectedProviderID = provider.id
        } label: {
            HStack(spacing: 8) {
                Image(systemName: provider.kind.systemImage)
                    .font(.system(size: 12))
                    .foregroundStyle(active ? MagpiePalette.accent : MagpiePalette.fgSecondary)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(provider.name)
                            .font(.system(size: 12, weight: active ? .semibold : .medium))
                            .lineLimit(1)
                        if !provider.isEnabled {
                            MagpieBadge(text: "OFF", tint: MagpiePalette.fgMuted)
                        }
                    }
                    Text("\(provider.kind.label) · \(provider.nodes.count) nodes")
                        .font(.system(size: 10))
                        .foregroundStyle(provider.lastUpdateError != nil ? MagpiePalette.rose : MagpiePalette.fgMuted)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(active ? MagpiePalette.accent.opacity(0.10) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(active ? MagpiePalette.accent.opacity(0.4) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func providerDetailView(_ provider: Provider) -> some View {
        VStack(spacing: 0) {
            // Header
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(provider.name)
                                .font(.system(size: 18, weight: .semibold))
                            MagpieBadge(text: provider.kind.label, tint: MagpiePalette.accent, monospaced: false)
                        }
                        if let url = provider.subscriptionURL, !url.isEmpty {
                            Text(url)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(MagpiePalette.fgMuted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else if let updated = provider.updatedAt {
                            Text("Updated \(updated.formatted(date: .abbreviated, time: .shortened))")
                                .font(.system(size: 11))
                                .foregroundStyle(MagpiePalette.fgMuted)
                        }
                    }
                    Spacer()

                    Toggle("Enabled", isOn: Binding(
                        get: { provider.isEnabled },
                        set: { newValue in
                            var updated = provider
                            updated.isEnabled = newValue
                            store.updateProvider(updated)
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Menu {
                        if provider.kind == .subscription {
                            Button("Refresh Now") {
                                Task { await store.refreshSubscription(providerID: provider.id) }
                            }
                            Toggle("Auto-update on Launch", isOn: Binding(
                                get: { provider.autoUpdateOnLaunch },
                                set: { val in
                                    var updated = provider
                                    updated.autoUpdateOnLaunch = val
                                    store.updateProvider(updated)
                                }
                            ))
                            Divider()
                        }
                        Button("Delete Provider", role: .destructive) {
                            store.deleteProvider(id: provider.id)
                            selectedProviderID = store.state.providers.first?.id
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 15))
                            .foregroundStyle(MagpiePalette.fgSecondary)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                if let err = provider.lastUpdateError, !err.isEmpty {
                    MagpieBannerView(message: "Subscription error: \(err)", isError: true) {
                        var updated = provider
                        updated.lastUpdateError = nil
                        store.updateProvider(updated)
                    }
                }

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(MagpiePalette.fgMuted)
                        TextField("Search nodes…", text: $nodeSearch)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(MagpiePalette.card)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(MagpiePalette.line, lineWidth: 1))
                    .frame(maxWidth: 260)

                    Spacer()

                    if provider.kind == .subscription {
                        Button {
                            Task { await store.refreshSubscription(providerID: provider.id) }
                        } label: {
                            Label("Refresh", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .controlSize(.small)
                        .disabled(activity.isRefreshingSubscriptions)
                    }

                    Button {
                        Task { await store.probeProvider(provider.id) }
                    } label: {
                        Label("Ping", systemImage: "waveform.path.ecg")
                    }
                    .controlSize(.small)
                    .disabled(activity.isProbingLatency)

                    if provider.kind == .manual {
                        Button("Import Links") {
                            importText = NSPasteboard.general.string(forType: .string) ?? ""
                            showImportLinksSheet = true
                        }
                        .controlSize(.small)

                        Button {
                            editingNode = nil
                            showNodeEditor = true
                        } label: {
                            Label("Add Node", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MagpiePalette.accent)
                        .controlSize(.small)
                    } else if provider.kind == .customConfigFiles {
                        Button("Add Config File…") {
                            openFullConfigFilePicker(into: provider.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MagpiePalette.accent)
                        .controlSize(.small)
                    }
                }
            }
            .padding(16)
            .background(MagpiePalette.bg)

            Divider().overlay(MagpiePalette.line)

            ScrollView {
                let nodes = filteredNodes(provider.nodes)
                if nodes.isEmpty {
                    VStack(spacing: 8) {
                        Text(provider.nodes.isEmpty ? "No nodes in this provider" : "No nodes match your search")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MagpiePalette.fgSecondary)
                        if provider.kind == .subscription && provider.nodes.isEmpty {
                            Button("Refresh Subscription") {
                                Task { await store.refreshSubscription(providerID: provider.id) }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(MagpiePalette.accent)
                            .controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(nodes) { node in
                            nodeRow(node, provider: provider)
                        }
                    }
                    .padding(16)
                }
            }
            .background(MagpiePalette.bg)
        }
    }

    private func nodeRow(_ node: ProxyNode, provider: Provider) -> some View {
        let isSelected = (store.state.settings.primaryTarget == .node(node.id))
        return HStack(spacing: 12) {
            Button {
                store.selectPrimaryTarget(.node(node.id))
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(isSelected ? MagpiePalette.accent : MagpiePalette.fgMuted)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                Text(node.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(node.displayEndpoint)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MagpiePalette.fgMuted)
                    .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 5) {
                MagpieBadge(text: node.protocolBadge, tint: MagpiePalette.fgSecondary)
                if let tr = node.transportBadge {
                    MagpieBadge(text: tr, tint: MagpiePalette.fgSecondary)
                }
                if let sec = node.securityBadge {
                    MagpieBadge(text: sec, tint: MagpiePalette.accent)
                }
                if !node.isFullConfigFile {
                    LatencyBadge(latencyMs: node.latencyMs)
                }
            }

            Menu {
                Button("Use as Primary Target") {
                    store.selectPrimaryTarget(.node(node.id))
                }
                Button("Edit…") {
                    editingNode = node
                    showNodeEditor = true
                }
                if !node.isFullConfigFile {
                    if let link = NodeLinkImporter.exportShareLink(for: node) {
                        Button("Copy Share Link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(link, forType: .string)
                            store.showBanner("Copied share link for \(node.name).", isError: false)
                        }
                    }
                    Button("Copy Outbound JSON") {
                        let json = NodeLinkImporter.exportOutboundJSON(for: node)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(json, forType: .string)
                        store.showBanner("Copied JSON for \(node.name).", isError: false)
                    }
                    Button("Duplicate") {
                        store.duplicateNode(node, inProviderID: provider.id)
                    }
                }
                Divider()
                Button("Delete", role: .destructive) {
                    store.deleteNode(id: node.id, fromProviderID: provider.id)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12))
                    .foregroundStyle(MagpiePalette.fgSecondary)
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(isSelected ? MagpiePalette.accent.opacity(0.08) : MagpiePalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isSelected ? MagpiePalette.accent.opacity(0.45) : MagpiePalette.line, lineWidth: 1)
        )
    }

    private func filteredNodes(_ nodes: [ProxyNode]) -> [ProxyNode] {
        let q = nodeSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nodes }
        return nodes.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.displayEndpoint.localizedCaseInsensitiveContains(q)
                || $0.protocolBadge.localizedCaseInsensitiveContains(q)
        }
    }

    private var addSubscriptionSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Subscription Provider")
                .font(.system(size: 15, weight: .semibold))
            TextField("Provider Name (e.g. Airport A)", text: $newProviderName)
                .textFieldStyle(.roundedBorder)
            TextField("https://example.com/sub", text: $newSubscriptionURL)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
            HStack {
                Spacer()
                Button("Cancel") { showAddSubscriptionSheet = false }
                Button("Add & Fetch") {
                    let url = newSubscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = newProviderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !url.isEmpty else { return }
                    let provider = Provider(
                        name: name.isEmpty ? (URL(string: url)?.host ?? "Subscription") : name,
                        kind: .subscription,
                        subscriptionURL: url,
                        isEnabled: true,
                        autoUpdateOnLaunch: true
                    )
                    store.addProvider(provider)
                    selectedProviderID = provider.id
                    showAddSubscriptionSheet = false
                    Task { await store.refreshSubscription(providerID: provider.id) }
                }
                .buttonStyle(.borderedProminent)
                .tint(MagpiePalette.accent)
            }
        }
        .padding(18)
        .frame(width: 440)
    }

    private var addManualProviderSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Manual Provider")
                .font(.system(size: 15, weight: .semibold))
            TextField("Provider Name (e.g. Self-Hosted)", text: $newProviderName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { showAddManualProviderSheet = false }
                Button("Create") {
                    let name = newProviderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let provider = Provider(name: name.isEmpty ? "Manual Group" : name, kind: .manual)
                    store.addProvider(provider)
                    selectedProviderID = provider.id
                    showAddManualProviderSheet = false
                }
                .buttonStyle(.borderedProminent)
                .tint(MagpiePalette.accent)
            }
        }
        .padding(18)
        .frame(width: 380)
    }

    private var importLinksSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Share Links or JSON")
                .font(.system(size: 15, weight: .semibold))
            Text("Paste vless://, vmess://, trojan://, ss:// links, base64 subscription text, or Xray outbound JSON.")
                .font(.system(size: 11))
                .foregroundStyle(MagpiePalette.fgSecondary)
            TextEditor(text: $importText)
                .font(.system(size: 11, design: .monospaced))
                .frame(height: 180)
                .padding(6)
                .background(MagpiePalette.card)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(MagpiePalette.line, lineWidth: 1))
            HStack {
                Spacer()
                Button("Cancel") { showImportLinksSheet = false }
                Button("Import") {
                    let targetID = selectedProvider?.kind == .manual ? selectedProvider?.id : nil
                    _ = store.importNodes(from: importText, intoProviderID: targetID)
                    showImportLinksSheet = false
                }
                .buttonStyle(.borderedProminent)
                .tint(MagpiePalette.accent)
            }
        }
        .padding(18)
        .frame(width: 520)
    }

    private func openJSONFilePicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                let targetID = selectedProvider?.kind == .manual ? selectedProvider?.id : nil
                _ = store.importNodes(from: text, intoProviderID: targetID)
            }
        }
    }

    private func openFullConfigFilePicker(into providerID: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK else { return }

        let targetID: UUID
        if let providerID = providerID {
            targetID = providerID
        } else if let existing = store.state.providers.first(where: { $0.kind == .customConfigFiles }) {
            targetID = existing.id
        } else {
            let created = Provider(name: "Custom Configs", kind: .customConfigFiles)
            store.addProvider(created)
            targetID = created.id
        }

        for url in panel.urls {
            let node = ProxyNode(name: url.lastPathComponent, payload: .fullConfigFile(url.path))
            store.upsertNode(node, inProviderID: targetID)
        }
        selectedProviderID = targetID
    }
}
