import SwiftUI

struct QuickPanelView: View {
    @ObservedObject var store: GatewayStore
    @ObservedObject var runtime: RuntimeStatus
    @ObservedObject var activity: ProviderActivity
    let onOpenMainWindow: (MainNavSection?) -> Void
    let onQuit: () -> Void

    @State private var searchText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(MagpiePalette.line)

            VStack(spacing: 10) {
                // Mode Pill Switcher
                MagpiePillTabs(
                    items: ProxyModeChoice.allCases,
                    selection: Binding(
                        get: { store.state.settings.proxyMode },
                        set: { store.setProxyMode($0) }
                    ),
                    title: { $0.label },
                    compact: true
                )

                // Monospaced endpoint bar
                HStack(spacing: 6) {
                    Text("SOCKS :\(String(store.state.settings.socksPort))")
                    Text("·").foregroundStyle(MagpiePalette.fgMuted)
                    Text("HTTP :\(String(store.state.settings.httpPort))")
                    if store.state.settings.proxyMode == .tun {
                        Text("·").foregroundStyle(MagpiePalette.fgMuted)
                        Text(store.state.settings.useNativeXrayTun ? "Xray TUN" : "tun2socks")
                    }
                    Spacer()
                    Button {
                        store.copyShellExportCommand()
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(MagpiePalette.fgSecondary)
                    .help("Copy shell proxy export command")
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(MagpiePalette.fgSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(MagpiePalette.subtle)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                // Routing Profile inline selector
                HStack(spacing: 8) {
                    Label("Routing", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MagpiePalette.fgSecondary)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { store.state.settings.activeRoutingProfileID },
                        set: { store.selectRoutingProfile($0) }
                    )) {
                        ForEach(store.state.routingProfiles) { profile in
                            Text(profile.name).tag(profile.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 190)
                }

                // Search target
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(MagpiePalette.fgMuted)
                    TextField("Filter groups or nodes…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(MagpiePalette.fgMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(MagpiePalette.card)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(MagpiePalette.line, lineWidth: 1))
            }
            .padding(12)

            Divider().overlay(MagpiePalette.line)

            // Target list
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    let groups = filteredGroups()
                    if !groups.isEmpty {
                        Section {
                            Text("ROUTING GROUPS")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(MagpiePalette.fgMuted)
                                .padding(.horizontal, 4)
                            ForEach(groups) { group in
                                quickGroupRow(group)
                            }
                        }
                    }

                    let sections = matchingProviders()
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.nodes) { node in
                                quickNodeRow(node)
                            }
                        } header: {
                            HStack {
                                Text(section.name.uppercased())
                                    .font(.system(size: 10, weight: .semibold))
                                Spacer()
                                Text("\(section.nodes.count)")
                                    .font(.system(size: 10, design: .monospaced))
                            }
                            .foregroundStyle(MagpiePalette.fgMuted)
                            .padding(.horizontal, 4)
                        }
                    }

                    if groups.isEmpty && sections.isEmpty {
                        VStack(spacing: 6) {
                            Text("No matching targets")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(MagpiePalette.fgSecondary)
                            Button("Open Providers") {
                                onOpenMainWindow(.providers)
                            }
                            .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                }
                .padding(12)
            }

            Divider().overlay(MagpiePalette.line)

            footerBar
        }
        .frame(width: 368, height: 510)
        .background(MagpiePalette.bg)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            StatusIndicatorDot(isActive: runtime.isCoreRunning, size: 8)
            Text("V2RayXS")
                .font(.system(size: 13, weight: .semibold))
            MagpieBadge(text: shortCoreVersion(from: store.coreVersionLine), tint: MagpiePalette.accent)
            Spacer()
            Toggle("", isOn: Binding(
                get: { store.state.settings.proxyEnabled },
                set: { _ in store.toggleCoreEnabled() }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()

            Button {
                onOpenMainWindow(nil)
            } label: {
                Image(systemName: "macwindow")
                    .font(.system(size: 12))
                    .foregroundStyle(MagpiePalette.fgSecondary)
                    .frame(width: 24, height: 24)
                    .background(MagpiePalette.subtle)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Open Main Window")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(MagpiePalette.card)
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            footerIconButton(icon: "arrow.triangle.2.circlepath", title: "Subs", spinning: activity.isRefreshingSubscriptions) {
                Task { await store.refreshAllSubscriptions() }
            }
            footerIconButton(icon: "waveform.path.ecg", title: "Ping", spinning: activity.isProbingLatency) {
                Task { await store.probeAllNodes() }
            }
            footerIconButton(icon: "doc.plaintext", title: "Logs") {
                onOpenMainWindow(.logs)
            }
            footerIconButton(icon: "gearshape", title: "Settings") {
                onOpenMainWindow(.settings)
            }
            Spacer()
            Button {
                onQuit()
            } label: {
                Text("Quit")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MagpiePalette.rose)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(MagpiePalette.card)
    }

    private func footerIconButton(icon: String, title: String, spinning: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if spinning {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                } else {
                    Image(systemName: icon).font(.system(size: 11))
                }
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(MagpiePalette.fgSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(MagpiePalette.subtle.opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(spinning)
    }

    private func quickGroupRow(_ group: RoutingGroup) -> some View {
        let isSelected = (store.state.settings.primaryTarget == .group(group.id))
        let count = store.memberSummary(for: group).count
        return Button {
            store.selectPrimaryTarget(.group(group.id))
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "square.grid.2x2")
                    .font(.system(size: 12))
                    .foregroundStyle(isSelected ? MagpiePalette.accent : MagpiePalette.fgSecondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(group.name)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                    Text("\(group.displayHandle) · \(group.strategy.label) · \(count)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(MagpiePalette.fgMuted)
                        .lineLimit(1)
                }
                Spacer()
                MagpieBadge(text: "GROUP", tint: MagpiePalette.accent)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(isSelected ? MagpiePalette.accent.opacity(0.10) : MagpiePalette.card)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isSelected ? MagpiePalette.accent.opacity(0.45) : MagpiePalette.line, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func quickNodeRow(_ node: ProxyNode) -> some View {
        let isSelected = (store.state.settings.primaryTarget == .node(node.id))
        return Button {
            store.selectPrimaryTarget(.node(node.id))
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? MagpiePalette.accent : MagpiePalette.fgMuted)
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.name)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                    Text(node.displayEndpoint)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(MagpiePalette.fgMuted)
                        .lineLimit(1)
                }
                Spacer()
                MagpieBadge(text: node.protocolBadge, tint: MagpiePalette.fgSecondary)
                if !node.isFullConfigFile {
                    LatencyBadge(latencyMs: node.latencyMs)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(isSelected ? MagpiePalette.accent.opacity(0.10) : MagpiePalette.card)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isSelected ? MagpiePalette.accent.opacity(0.45) : MagpiePalette.line, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func filteredGroups() -> [RoutingGroup] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return store.state.routingGroups }
        return store.state.routingGroups.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.slug.localizedCaseInsensitiveContains(q)
        }
    }

    private func matchingProviders() -> [Provider] {
        store.state.providers.compactMap { provider in
            guard provider.isEnabled else { return nil }
            var section = provider
            section.nodes = filteredNodes(in: provider)
            return section.nodes.isEmpty ? nil : section
        }
    }

    private func filteredNodes(in provider: Provider) -> [ProxyNode] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return provider.nodes }
        return provider.nodes.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.displayEndpoint.localizedCaseInsensitiveContains(q)
                || $0.protocolBadge.localizedCaseInsensitiveContains(q)
        }
    }
}
