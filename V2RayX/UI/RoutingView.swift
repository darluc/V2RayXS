import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct RoutingView: View {
    enum RoutingTab: String, CaseIterable, Identifiable {
        case groups
        case rules
        case dnsAndPac
        var id: String { rawValue }
        var label: String {
            switch self {
            case .groups: return "Routing Groups"
            case .rules: return "Profiles & Rules"
            case .dnsAndPac: return "DNS & PAC"
            }
        }
    }

    @ObservedObject var store: GatewayStore
    @State private var tab: RoutingTab = .groups
    @State private var editingGroup: RoutingGroup?
    @State private var showGroupSheet: Bool = false
    @State private var editingRule: RoutingRule?
    @State private var showRuleSheet: Bool = false
    @State private var selectedProfileID: UUID?
    @State private var dnsText: String = ""
    @State private var newProfileName: String = ""
    @State private var showNewProfileSheet: Bool = false

    private var activeEditedProfile: RoutingProfile {
        if let id = selectedProfileID, let found = store.state.routingProfiles.first(where: { $0.id == id }) {
            return found
        }
        return store.state.activeRoutingProfile()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Routing")
                    .font(.system(size: 18, weight: .semibold))
                Spacer()
                MagpiePillTabs(items: RoutingTab.allCases, selection: $tab, title: { $0.label }, compact: true)
                    .frame(width: 340)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .background(MagpiePalette.card)

            Divider().overlay(MagpiePalette.line)

            switch tab {
            case .groups:
                groupsTabView
            case .rules:
                rulesTabView
            case .dnsAndPac:
                dnsAndPacTabView
            }
        }
        .background(MagpiePalette.bg)
        .onAppear {
            selectedProfileID = store.state.settings.activeRoutingProfileID
            dnsText = store.state.settings.dnsServers.joined(separator: "\n")
        }
        .sheet(isPresented: $showGroupSheet) {
            RoutingGroupEditorSheet(
                store: store,
                initialGroup: editingGroup,
                onSave: { group in
                    store.upsertGroup(group)
                    showGroupSheet = false
                },
                onCancel: { showGroupSheet = false }
            )
        }
        .sheet(isPresented: $showRuleSheet) {
            RoutingRuleEditorSheet(
                store: store,
                initialRule: editingRule,
                onSave: { rule in
                    var profile = activeEditedProfile
                    if let idx = profile.rules.firstIndex(where: { $0.id == rule.id }) {
                        profile.rules[idx] = rule
                    } else {
                        profile.rules.append(rule)
                    }
                    store.upsertRoutingProfile(profile)
                    showRuleSheet = false
                },
                onCancel: { showRuleSheet = false }
            )
        }
        .sheet(isPresented: $showNewProfileSheet) {
            VStack(alignment: .leading, spacing: 12) {
                Text("New Routing Profile")
                    .font(.system(size: 15, weight: .semibold))
                TextField("e.g. Work Split Tunnel", text: $newProfileName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { showNewProfileSheet = false }
                    Button("Create") {
                        let name = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let created = RoutingProfile(
                            name: name.isEmpty ? "Custom Profile" : name,
                            isBuiltIn: false,
                            domainStrategy: "IPIfNonMatch",
                            rules: [],
                            finalTarget: .main
                        )
                        store.upsertRoutingProfile(created)
                        selectedProfileID = created.id
                        showNewProfileSheet = false
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MagpiePalette.accent)
                }
            }
            .padding(18)
            .frame(width: 360)
        }
    }

    // MARK: - Groups Tab

    private var groupsTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Virtual routing groups pool nodes across providers for automatic failover, latency-based selection, or round-robin balancing.")
                            .font(.system(size: 12))
                            .foregroundStyle(MagpiePalette.fgSecondary)
                    }
                    Spacer()
                    Button {
                        editingGroup = nil
                        showGroupSheet = true
                    } label: {
                        Label("New Group", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MagpiePalette.accent)
                    .controlSize(.small)
                }

                ForEach(store.state.routingGroups) { group in
                    let members = store.state.resolveMembers(for: group)
                    let isPrimary = store.state.settings.primaryTarget == .group(group.id)
                    MagpieCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Text(group.name)
                                    .font(.system(size: 14, weight: .semibold))
                                MagpieBadge(text: group.displayHandle, tint: MagpiePalette.accent)
                                MagpieBadge(text: group.strategy.label, tint: MagpiePalette.fgSecondary, monospaced: false)
                                if isPrimary {
                                    MagpieBadge(text: "PRIMARY", tint: MagpiePalette.emerald, filled: true)
                                }
                                Spacer()
                                if !isPrimary {
                                    Button("Use as Primary") {
                                        store.selectPrimaryTarget(.group(group.id))
                                    }
                                    .controlSize(.small)
                                }
                                Button("Edit") {
                                    editingGroup = group
                                    showGroupSheet = true
                                }
                                .controlSize(.small)
                                Button {
                                    store.deleteGroup(id: group.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(MagpiePalette.rose)
                                }
                                .buttonStyle(.plain)
                            }

                            HStack(spacing: 8) {
                                Text(group.includeAllProviders ? "All enabled providers" : "\(group.providerIDs.count) selected provider(s)")
                                if !group.nameFilter.isEmpty {
                                    Text("·").foregroundStyle(MagpiePalette.fgMuted)
                                    Text("filter: /\(group.nameFilter)/")
                                        .font(.system(size: 11, design: .monospaced))
                                }
                                Spacer()
                                Text("\(members.count) matched nodes")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(MagpiePalette.fgSecondary)
                            }
                            .font(.system(size: 11))
                            .foregroundStyle(MagpiePalette.fgMuted)

                            if !members.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(members.prefix(12)) { node in
                                            HStack(spacing: 4) {
                                                Text(node.name).font(.system(size: 11))
                                                if let ms = node.latencyMs {
                                                    Text("\(ms)ms")
                                                        .font(.system(size: 9, design: .monospaced))
                                                        .foregroundStyle(MagpiePalette.emerald)
                                                }
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(MagpiePalette.subtle)
                                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                        }
                                        if members.count > 12 {
                                            Text("+\(members.count - 12) more")
                                                .font(.system(size: 11))
                                                .foregroundStyle(MagpiePalette.fgMuted)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    // MARK: - Profiles & Rules Tab

    private var rulesTabView: some View {
        let profile = activeEditedProfile
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Picker("Profile", selection: Binding(
                        get: { profile.id },
                        set: { selectedProfileID = $0 }
                    )) {
                        ForEach(store.state.routingProfiles) { p in
                            Text(p.name + (p.isBuiltIn ? " (Built-in)" : "")).tag(p.id)
                        }
                    }
                    .frame(maxWidth: 300)

                    if store.state.settings.activeRoutingProfileID != profile.id {
                        Button("Activate Profile") {
                            store.selectRoutingProfile(profile.id)
                        }
                        .controlSize(.small)
                    } else {
                        MagpieBadge(text: "ACTIVE", tint: MagpiePalette.emerald, filled: true)
                    }

                    Spacer()

                    Button("New Profile") {
                        newProfileName = ""
                        showNewProfileSheet = true
                    }
                    .controlSize(.small)

                    if !profile.isBuiltIn {
                        Button(role: .destructive) {
                            store.deleteRoutingProfile(id: profile.id)
                            selectedProfileID = store.state.settings.activeRoutingProfileID
                        } label: {
                            Image(systemName: "trash")
                        }
                        .controlSize(.small)
                    }
                }

                MagpieCard(padding: 12) {
                    HStack {
                        Text("Domain Strategy")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { profile.domainStrategy },
                            set: { newValue in
                                var copy = profile
                                copy.domainStrategy = newValue
                                store.upsertRoutingProfile(copy)
                            }
                        )) {
                            Text("AsIs").tag("AsIs")
                            Text("IPIfNonMatch").tag("IPIfNonMatch")
                            Text("IPOnDemand").tag("IPOnDemand")
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }
                }

                HStack {
                    MagpieSectionHeader(title: "Ordered Rules", subtitle: "First matching rule wins")
                    Button {
                        editingRule = nil
                        showRuleSheet = true
                    } label: {
                        Label("Add Rule", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MagpiePalette.accent)
                    .controlSize(.small)
                }

                if profile.rules.isEmpty {
                    MagpieCard(padding: 18) {
                        Text("No conditional rules in this profile. All traffic falls through to the final target below.")
                            .font(.system(size: 12))
                            .foregroundStyle(MagpiePalette.fgSecondary)
                    }
                } else {
                    ForEach(Array(profile.rules.enumerated()), id: \.element.id) { index, rule in
                        MagpieCard(padding: 11) {
                            HStack(spacing: 10) {
                                Toggle("", isOn: Binding(
                                    get: { rule.isEnabled },
                                    set: { val in
                                        var copy = profile
                                        copy.rules[index].isEnabled = val
                                        store.upsertRoutingProfile(copy)
                                    }
                                ))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .labelsHidden()

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rule.name.isEmpty ? "Rule \(index + 1)" : rule.name)
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(rule.summary)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(MagpiePalette.fgMuted)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Image(systemName: "arrow.right")
                                    .font(.system(size: 10))
                                    .foregroundStyle(MagpiePalette.fgMuted)
                                MagpieBadge(text: store.targetDisplayName(rule.target), tint: MagpiePalette.accent)

                                HStack(spacing: 4) {
                                    Button {
                                        guard index > 0 else { return }
                                        var copy = profile
                                        copy.rules.swapAt(index, index - 1)
                                        store.upsertRoutingProfile(copy)
                                    } label: {
                                        Image(systemName: "chevron.up").font(.system(size: 10))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(index == 0)

                                    Button {
                                        guard index < profile.rules.count - 1 else { return }
                                        var copy = profile
                                        copy.rules.swapAt(index, index + 1)
                                        store.upsertRoutingProfile(copy)
                                    } label: {
                                        Image(systemName: "chevron.down").font(.system(size: 10))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(index == profile.rules.count - 1)

                                    Button("Edit") {
                                        editingRule = rule
                                        showRuleSheet = true
                                    }
                                    .controlSize(.mini)

                                    Button {
                                        var copy = profile
                                        copy.rules.remove(at: index)
                                        store.upsertRoutingProfile(copy)
                                    } label: {
                                        Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(MagpiePalette.rose)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                // Catch-all Final Target
                MagpieCard(padding: 12) {
                    InlineMappingRow(icon: "flag.checkered", label: "Final Catch-All Target", hint: "Applies when no rule above matches") {
                        RoutingTargetPicker(store: store, selection: Binding(
                            get: { profile.finalTarget },
                            set: { val in
                                var copy = profile
                                copy.finalTarget = val
                                store.upsertRoutingProfile(copy)
                            }
                        ))
                    }
                }
            }
            .padding(20)
        }
    }

    // MARK: - DNS & PAC Tab

    private var dnsAndPacTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                MagpieCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("DNS Servers (one per line)")
                            .font(.system(size: 13, weight: .semibold))
                        TextEditor(text: $dnsText)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(height: 110)
                            .padding(6)
                            .background(MagpiePalette.subtle)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        HStack {
                            Spacer()
                            Button("Save & Apply DNS") {
                                let parsed = dnsText
                                    .components(separatedBy: CharacterSet(charactersIn: "\n,"))
                                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                    .filter { !$0.isEmpty }
                                store.state.settings.dnsServers = parsed.isEmpty ? ["localhost"] : parsed
                                if store.state.settings.proxyEnabled {
                                    store.applyRuntime()
                                }
                                store.showBanner("Updated DNS servers.", isError: false)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(MagpiePalette.accent)
                            .controlSize(.small)
                        }
                    }
                }

                MagpieCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("PAC Auto-Configuration")
                            .font(.system(size: 13, weight: .semibold))
                        HStack {
                            Text("Active PAC File")
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { store.state.settings.selectedPacFileName },
                                set: {
                                    store.state.settings.selectedPacFileName = $0
                                    if store.state.settings.proxyEnabled { store.applyRuntime() }
                                }
                            )) {
                                ForEach(store.availablePacFiles, id: \.self) { file in
                                    Text(file).tag(file)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 220)
                        }

                        HStack(spacing: 8) {
                            Text(store.runner.pacURL)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(MagpiePalette.fgSecondary)
                            Spacer()
                            Button("Copy URL") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(store.runner.pacURL, forType: .string)
                                store.showBanner("Copied PAC URL.", isError: false)
                            }
                            .controlSize(.small)
                            Button("Reveal in Finder") {
                                store.runner.revealPacFile(inFinder: store.state.settings.selectedPacFileName)
                            }
                            .controlSize(.small)
                            Button("Reset Default") {
                                var err: NSString?
                                if store.runner.resetPacFile(toDefault: store.state.settings.selectedPacFileName, error: &err) {
                                    store.showBanner("Reset PAC file to default template.", isError: false)
                                } else {
                                    store.showBanner((err as String?) ?? "Failed to reset PAC.", isError: true)
                                }
                            }
                            .controlSize(.small)
                        }
                        .padding(8)
                        .background(MagpiePalette.subtle)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }
            .padding(20)
        }
    }
}

// MARK: - Supporting Pickers & Sheets

struct RoutingTargetPicker: View {
    @ObservedObject var store: GatewayStore
    @Binding var selection: RoutingTarget

    var body: some View {
        Menu {
            Button("Main Target") { selection = .main }
            Button("Direct") { selection = .direct }
            Button("Block") { selection = .block }
            if !store.state.routingGroups.isEmpty {
                Divider()
                Section("Routing Groups") {
                    ForEach(store.state.routingGroups) { group in
                        Button("\(group.name) (\(group.displayHandle))") {
                            selection = .group(group.id)
                        }
                    }
                }
            }
            let nodes = store.state.allNodes().filter { !$0.isFullConfigFile }
            if !nodes.isEmpty {
                Divider()
                Section("Nodes") {
                    ForEach(nodes.prefix(40)) { node in
                        Button(node.name) {
                            selection = .node(node.id)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(store.targetDisplayName(selection))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(MagpiePalette.accent)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(MagpiePalette.subtle)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

struct RoutingGroupEditorSheet: View {
    @ObservedObject var store: GatewayStore
    let initialGroup: RoutingGroup?
    let onSave: (RoutingGroup) -> Void
    let onCancel: () -> Void

    @State private var name: String = ""
    @State private var slug: String = ""
    @State private var strategy: RoutingGroupStrategy = .leastPing
    @State private var includeAllProviders: Bool = true
    @State private var selectedProviderIDs: Set<UUID> = []
    @State private var nameFilter: String = ""
    @State private var pinnedNodeID: UUID?
    @State private var fallbackNodeID: UUID?

    init(store: GatewayStore, initialGroup: RoutingGroup?, onSave: @escaping (RoutingGroup) -> Void, onCancel: @escaping () -> Void) {
        self.store = store
        self.initialGroup = initialGroup
        self.onSave = onSave
        self.onCancel = onCancel
        if let g = initialGroup {
            _name = State(initialValue: g.name)
            _slug = State(initialValue: g.slug)
            _strategy = State(initialValue: g.strategy)
            _includeAllProviders = State(initialValue: g.includeAllProviders)
            _selectedProviderIDs = State(initialValue: Set(g.providerIDs))
            _nameFilter = State(initialValue: g.nameFilter)
            _pinnedNodeID = State(initialValue: g.pinnedNodeID)
            _fallbackNodeID = State(initialValue: g.fallbackNodeID)
        }
    }

    private var previewGroup: RoutingGroup {
        RoutingGroup(
            id: initialGroup?.id ?? UUID(),
            name: name.isEmpty ? "Group" : name,
            slug: slug.isEmpty ? RoutingGroup.makeSlug(from: name) : RoutingGroup.makeSlug(from: slug),
            strategy: strategy,
            includeAllProviders: includeAllProviders,
            providerIDs: Array(selectedProviderIDs),
            nameFilter: nameFilter,
            pinnedNodeID: pinnedNodeID,
            fallbackNodeID: fallbackNodeID
        )
    }

    var body: some View {
        let matched = store.state.resolveMembers(for: previewGroup)
        VStack(alignment: .leading, spacing: 14) {
            Text(initialGroup == nil ? "New Routing Group" : "Edit Routing Group")
                .font(.system(size: 15, weight: .semibold))

            HStack {
                TextField("Group Name (e.g. Fast Asia)", text: $name)
                    .textFieldStyle(.roundedBorder)
                TextField("slug", text: $slug)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 140)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Strategy").font(.system(size: 12, weight: .medium))
                MagpiePillTabs(
                    items: RoutingGroupStrategy.allCases,
                    selection: $strategy,
                    title: { $0.label },
                    compact: true
                )
                Text(strategy.description)
                    .font(.system(size: 11))
                    .foregroundStyle(MagpiePalette.fgMuted)
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle("Include all enabled providers", isOn: $includeAllProviders)
                if !includeAllProviders {
                    ForEach(store.state.providers) { provider in
                        Toggle(provider.name, isOn: Binding(
                            get: { selectedProviderIDs.contains(provider.id) },
                            set: { on in
                                if on { selectedProviderIDs.insert(provider.id) }
                                else { selectedProviderIDs.remove(provider.id) }
                            }
                        ))
                        .font(.system(size: 12))
                    }
                }
            }

            TextField("Optional node name regex / keyword filter (e.g. HK|JP|SG)", text: $nameFilter)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))

            if strategy == .manualPin && !matched.isEmpty {
                Picker("Pinned Node", selection: $pinnedNodeID) {
                    Text("First matched").tag(Optional<UUID>.none)
                    ForEach(matched) { node in
                        Text(node.name).tag(Optional(node.id))
                    }
                }
            }

            Text("Matched preview: \(matched.count) node(s)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(matched.isEmpty ? MagpiePalette.amber : MagpiePalette.emerald)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save") {
                    onSave(previewGroup)
                }
                .buttonStyle(.borderedProminent)
                .tint(MagpiePalette.accent)
            }
        }
        .padding(18)
        .frame(width: 500)
    }
}

struct RoutingRuleEditorSheet: View {
    @ObservedObject var store: GatewayStore
    let initialRule: RoutingRule?
    let onSave: (RoutingRule) -> Void
    let onCancel: () -> Void

    @State private var name: String = ""
    @State private var domainsText: String = ""
    @State private var ipsText: String = ""
    @State private var processesText: String = ""
    @State private var port: String = ""
    @State private var network: String = ""
    @State private var inboundTagsText: String = ""
    @State private var protocolsText: String = ""
    @State private var target: RoutingTarget = .direct

    init(store: GatewayStore, initialRule: RoutingRule?, onSave: @escaping (RoutingRule) -> Void, onCancel: @escaping () -> Void) {
        self.store = store
        self.initialRule = initialRule
        self.onSave = onSave
        self.onCancel = onCancel
        if let r = initialRule {
            _name = State(initialValue: r.name)
            _domainsText = State(initialValue: r.domains.joined(separator: "\n"))
            _ipsText = State(initialValue: r.ips.joined(separator: "\n"))
            _processesText = State(initialValue: r.processes.joined(separator: "\n"))
            _port = State(initialValue: r.port)
            _network = State(initialValue: r.network)
            _inboundTagsText = State(initialValue: r.inboundTags.joined(separator: ","))
            _protocolsText = State(initialValue: r.protocols.joined(separator: ","))
            _target = State(initialValue: r.target)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(initialRule == nil ? "New Routing Rule" : "Edit Routing Rule")
                .font(.system(size: 15, weight: .semibold))

            TextField("Rule Name (e.g. AI Services -> US)", text: $name)
                .textFieldStyle(.roundedBorder)

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Domains / geosite (one per line)").font(.system(size: 11, weight: .medium))
                    TextEditor(text: $domainsText)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: 100)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(MagpiePalette.line, lineWidth: 1))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("IPs / geoip (one per line)").font(.system(size: 11, weight: .medium))
                    TextEditor(text: $ipsText)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: 100)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(MagpiePalette.line, lineWidth: 1))
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text("Applications & Processes (one per line)")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Button("Choose App / Binary…") {
                        pickAppOrBinary()
                    }
                    .controlSize(.small)

                    Menu("Running Apps") {
                        let running = runningAppChoices()
                        if running.isEmpty {
                            Text("No active apps found")
                        } else {
                            ForEach(running, id: \.matchRule) { item in
                                Button(item.displayName) {
                                    appendProcessEntry(item.matchRule)
                                }
                            }
                        }
                        Divider()
                        Button("Xray Core Self (self/)") { appendProcessEntry("self/") }
                        Button("curl (CLI)") { appendProcessEntry("curl") }
                        Button("git-remote-https (Git HTTPS)") { appendProcessEntry("git-remote-https") }
                        Button("ssh (SSH)") { appendProcessEntry("ssh") }
                    }
                    .controlSize(.small)
                    .fixedSize()
                }

                TextEditor(text: $processesText)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(height: 84)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(MagpiePalette.line, lineWidth: 1))

                Text("Tip: /Applications/App.app/ matches the app and all bundle helper subprocesses; /path/to/bin matches an exact binary; curl matches by process name. Requires TUN mode (or app traffic routed via local SOCKS/HTTP).")
                    .font(.system(size: 10))
                    .foregroundStyle(MagpiePalette.fgMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                TextField("Port (e.g. 443 or 80,443)", text: $port)
                    .textFieldStyle(.roundedBorder)
                Picker("Network", selection: $network) {
                    Text("Any").tag("")
                    Text("tcp").tag("tcp")
                    Text("udp").tag("udp")
                    Text("tcp,udp").tag("tcp,udp")
                }
                .frame(width: 150)
            }

            HStack(spacing: 10) {
                TextField("Inbound tags (comma-sep)", text: $inboundTagsText)
                    .textFieldStyle(.roundedBorder)
                TextField("Protocols (http,tls,bittorrent)", text: $protocolsText)
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                Text("Route To").font(.system(size: 12, weight: .medium))
                Spacer()
                RoutingTargetPicker(store: store, selection: $target)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save Rule") {
                    let rule = RoutingRule(
                        id: initialRule?.id ?? UUID(),
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        isEnabled: initialRule?.isEnabled ?? true,
                        domains: splitLines(domainsText),
                        ips: splitLines(ipsText),
                        processes: splitLines(processesText),
                        port: port.trimmingCharacters(in: .whitespacesAndNewlines),
                        network: network,
                        inboundTags: splitCommas(inboundTagsText),
                        protocols: splitCommas(protocolsText),
                        target: target
                    )
                    onSave(rule)
                }
                .buttonStyle(.borderedProminent)
                .tint(MagpiePalette.accent)
            }
        }
        .padding(18)
        .frame(width: 560)
        .background(MagpiePalette.bg)
    }

    private func pickAppOrBinary() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle, .unixExecutable]
        guard panel.runModal() == .OK else { return }

        for url in panel.urls {
            let path = url.path
            if url.pathExtension.lowercased() == "app" || url.hasDirectoryPath {
                appendProcessEntry(path.hasSuffix("/") ? path : path + "/")
            } else {
                appendProcessEntry(path)
            }
        }
    }

    private func runningAppChoices() -> [(displayName: String, matchRule: String)] {
        var seen: Set<String> = []
        var choices: [(displayName: String, matchRule: String)] = []
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular || app.activationPolicy == .accessory else { continue }
            let matchRule: String
            if let bundleURL = app.bundleURL, bundleURL.pathExtension.lowercased() == "app" {
                let p = bundleURL.path
                matchRule = p.hasSuffix("/") ? p : p + "/"
            } else if let execURL = app.executableURL {
                matchRule = execURL.path
            } else {
                continue
            }
            guard seen.insert(matchRule).inserted else { continue }
            let label = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = (label?.isEmpty == false ? label! : URL(fileURLWithPath: matchRule).lastPathComponent)
            choices.append((displayName: displayName, matchRule: matchRule))
        }
        return choices.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private func appendProcessEntry(_ entry: String) {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var lines = splitLines(processesText)
        guard !lines.contains(trimmed) else { return }
        lines.append(trimmed)
        processesText = lines.joined(separator: "\n")
    }

    private func splitLines(_ raw: String) -> [String] {
        raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func splitCommas(_ raw: String) -> [String] {
        raw.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
