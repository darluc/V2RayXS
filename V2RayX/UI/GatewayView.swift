import SwiftUI

struct GatewayView: View {
    @ObservedObject var store: GatewayStore
    @ObservedObject var runtime: RuntimeStatus
    @ObservedObject var activity: ProviderActivity
    let onNavigate: (MainNavSection) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Hero Engine Status Card
                MagpieCard(padding: 16) {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill((runtime.isCoreRunning ? MagpiePalette.emerald : MagpiePalette.fgMuted).opacity(0.12))
                                .frame(width: 44, height: 44)
                            Image(systemName: runtime.isCoreRunning ? "bolt.shield.fill" : "bolt.slash.fill")
                                .font(.system(size: 19))
                                .foregroundStyle(runtime.isCoreRunning ? MagpiePalette.emerald : MagpiePalette.fgSecondary)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(runtime.isCoreRunning ? "Gateway Running" : "Gateway Stopped")
                                    .font(.system(size: 17, weight: .semibold))
                                MagpieBadge(text: shortCoreVersion(from: store.coreVersionLine), tint: MagpiePalette.accent)
                            }
                            HStack(spacing: 6) {
                                Text("SOCKS :\(String(store.state.settings.socksPort))")
                                Text("·").foregroundStyle(MagpiePalette.fgMuted)
                                Text("HTTP :\(String(store.state.settings.httpPort))")
                                Text("·").foregroundStyle(MagpiePalette.fgMuted)
                                Text("\(store.state.providers.lazy.filter(\.isEnabled).reduce(0) { $0 + $1.nodes.count }) nodes · \(store.state.providers.filter { $0.isEnabled }.count) providers")
                            }
                            .lineLimit(1)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(MagpiePalette.fgSecondary)
                        }

                        Spacer()

                        Button {
                            store.copyShellExportCommand()
                        } label: {
                            Label("Copy Proxy", systemImage: "terminal")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .controlSize(.regular)

                        Toggle("", isOn: Binding(
                            get: { store.state.settings.proxyEnabled },
                            set: { _ in store.toggleCoreEnabled() }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                    }
                }

                // Mode Switcher Bar
                VStack(alignment: .leading, spacing: 8) {
                    MagpieSectionHeader(title: "Traffic Mode")
                    MagpiePillTabs(
                        items: ProxyModeChoice.allCases,
                        selection: Binding(
                            get: { store.state.settings.proxyMode },
                            set: { store.setProxyMode($0) }
                        ),
                        title: { $0.label }
                    )
                    if store.state.settings.proxyMode == .tun {
                        HStack(spacing: 8) {
                            StatusIndicatorDot(isActive: runtime.tunStatusSummary.contains("active"), size: 6)
                            Text(runtime.tunStatusSummary)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(MagpiePalette.fgSecondary)
                            Spacer()
                            MagpieBadge(
                                text: store.state.settings.useNativeXrayTun && store.coreSupportsNativeTun ? "Native Xray TUN" : "tun2socks",
                                tint: MagpiePalette.accent
                            )
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(MagpiePalette.subtle)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }

                // Magpie-Style Traffic Flow Mapping Card
                VStack(alignment: .leading, spacing: 8) {
                    MagpieSectionHeader(title: "Traffic Routing Pipeline", subtitle: "Local listeners flow through the active routing profile to your primary target")
                    MagpieCard(padding: 12) {
                        InlineMappingRow(icon: "arrow.down.circle", label: "Inbound Listeners", hint: store.state.settings.shareOverLan ? "Listening on 0.0.0.0 (LAN shared)" : "Listening on 127.0.0.1 (local only)") {
                            HStack(spacing: 6) {
                                MagpieBadge(text: "SOCKS5 :\(store.state.settings.socksPort)", tint: MagpiePalette.fgSecondary)
                                MagpieBadge(text: "HTTP :\(store.state.settings.httpPort)", tint: MagpiePalette.fgSecondary)
                                if store.state.settings.proxyMode == .tun {
                                    MagpieBadge(text: "TUN", tint: MagpiePalette.accent)
                                }
                            }
                        }

                        Divider().overlay(MagpiePalette.line)

                        InlineMappingRow(icon: "point.topleft.down.curvedto.point.bottomright.up", label: "Routing Profile", hint: "\(store.state.activeRoutingProfile().rules.filter { $0.isEnabled }.count) active rules · \(store.state.activeRoutingProfile().domainStrategy)") {
                            Picker("", selection: Binding(
                                get: { store.state.settings.activeRoutingProfileID },
                                set: { store.selectRoutingProfile($0) }
                            )) {
                                ForEach(store.state.routingProfiles) { profile in
                                    Text(profile.name).tag(profile.id)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 240)
                        }

                        Divider().overlay(MagpiePalette.line)

                        InlineMappingRow(icon: "arrow.triangle.branch", label: "Primary Target", hint: primaryTargetHint()) {
                            primaryTargetPicker
                        }
                    }
                }

                // Quick Routing Groups & Nodes
                VStack(alignment: .leading, spacing: 8) {
                    MagpieSectionHeader(
                        title: "Routing Groups",
                        trailing: AnyView(
                            HStack(spacing: 8) {
                                Button("Manage") { onNavigate(.routing) }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(MagpiePalette.accent)
                            }
                        )
                    )

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
                        ForEach(store.state.routingGroups) { group in
                            let selected = store.state.settings.primaryTarget == .group(group.id)
                            let matchedCount = store.memberSummary(for: group).count
                            Button {
                                store.selectPrimaryTarget(.group(group.id))
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 6) {
                                        Text(group.name)
                                            .font(.system(size: 13, weight: .semibold))
                                            .lineLimit(1)
                                        Spacer()
                                        Text("\(matchedCount) nodes")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(MagpiePalette.fgMuted)
                                        if selected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(MagpiePalette.accent)
                                        }
                                    }
                                    HStack(spacing: 6) {
                                        MagpieBadge(text: group.displayHandle, tint: MagpiePalette.accent)
                                        MagpieBadge(text: group.strategy.label, tint: MagpiePalette.fgSecondary, monospaced: false)
                                        Spacer()
                                    }
                                }
                                .padding(12)
                                .background(selected ? MagpiePalette.accent.opacity(0.08) : MagpiePalette.card)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(selected ? MagpiePalette.accent.opacity(0.5) : MagpiePalette.line, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Quick Node Selection Strip
                VStack(alignment: .leading, spacing: 8) {
                    MagpieSectionHeader(
                        title: "Providers & Nodes",
                        trailing: AnyView(
                            HStack(spacing: 10) {
                                Button {
                                    Task { await store.refreshAllSubscriptions() }
                                } label: {
                                    HStack(spacing: 4) {
                                        if activity.isRefreshingSubscriptions {
                                            ProgressView().controlSize(.mini).scaleEffect(0.7)
                                        } else {
                                            Image(systemName: "arrow.triangle.2.circlepath")
                                        }
                                        Text("Refresh Subs")
                                    }
                                    .font(.system(size: 11, weight: .medium))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(MagpiePalette.fgSecondary)
                                .disabled(activity.isRefreshingSubscriptions)

                                Button {
                                    Task { await store.probeAllNodes() }
                                } label: {
                                    HStack(spacing: 4) {
                                        if activity.isProbingLatency {
                                            ProgressView().controlSize(.mini).scaleEffect(0.7)
                                        } else {
                                            Image(systemName: "waveform.path.ecg")
                                        }
                                        Text("Ping All")
                                    }
                                    .font(.system(size: 11, weight: .medium))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(MagpiePalette.fgSecondary)
                                .disabled(activity.isProbingLatency)

                                Button("Open Providers") { onNavigate(.providers) }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(MagpiePalette.accent)
                            }
                        )
                    )

                    let visibleNodes = Array(store.state.providers.lazy.filter(\.isEnabled).flatMap(\.nodes).prefix(24))
                    if visibleNodes.isEmpty {
                        MagpieCard(padding: 20) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("No nodes configured yet")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text("Add a subscription URL, import vless:// / vmess:// / trojan:// / ss:// links, or create a node manually.")
                                        .font(.system(size: 12))
                                        .foregroundStyle(MagpiePalette.fgSecondary)
                                }
                                Spacer()
                                Button("Add Nodes") { onNavigate(.providers) }
                                    .buttonStyle(.borderedProminent)
                                    .tint(MagpiePalette.accent)
                            }
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
                            ForEach(visibleNodes) { node in
                                let selected = store.state.settings.primaryTarget == .node(node.id)
                                Button {
                                    store.selectPrimaryTarget(.node(node.id))
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text(node.name)
                                                .font(.system(size: 12, weight: .semibold))
                                                .lineLimit(1)
                                            Spacer()
                                            if selected {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(MagpiePalette.accent)
                                            }
                                        }
                                        Text(node.displayEndpoint)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(MagpiePalette.fgMuted)
                                            .lineLimit(1)
                                        HStack(spacing: 4) {
                                            MagpieBadge(text: node.protocolBadge, tint: MagpiePalette.fgSecondary)
                                            if let tr = node.transportBadge {
                                                MagpieBadge(text: tr, tint: MagpiePalette.fgSecondary)
                                            }
                                            if let sec = node.securityBadge {
                                                MagpieBadge(text: sec, tint: MagpiePalette.accent)
                                            }
                                            Spacer()
                                            if !node.isFullConfigFile {
                                                LatencyBadge(latencyMs: node.latencyMs)
                                            }
                                        }
                                    }
                                    .padding(11)
                                    .background(selected ? MagpiePalette.accent.opacity(0.08) : MagpiePalette.card)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(selected ? MagpiePalette.accent.opacity(0.5) : MagpiePalette.line, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(MagpiePalette.bg)
    }

    private var primaryTargetPicker: some View {
        Menu {
            if !store.state.routingGroups.isEmpty {
                Section("Routing Groups") {
                    ForEach(store.state.routingGroups) { group in
                        Button {
                            store.selectPrimaryTarget(.group(group.id))
                        } label: {
                            HStack {
                                Text("\(group.name) (\(group.displayHandle))")
                                if store.state.settings.primaryTarget == .group(group.id) {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
            ForEach(store.state.providers.filter { $0.isEnabled && !$0.nodes.isEmpty }) { provider in
                Section(provider.name) {
                    ForEach(provider.nodes) { node in
                        Button {
                            store.selectPrimaryTarget(.node(node.id))
                        } label: {
                            HStack {
                                Text("\(node.name) [\(node.protocolBadge)]")
                                if store.state.settings.primaryTarget == .node(node.id) {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(store.primaryTargetDisplayName())
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(MagpiePalette.accent)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9))
                    .foregroundStyle(MagpiePalette.fgSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(MagpiePalette.subtle)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(MagpiePalette.line, lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func primaryTargetHint() -> String {
        guard let primary = store.state.settings.primaryTarget else { return "No target selected" }
        switch primary {
        case .group(let id):
            if let g = store.state.group(by: id) {
                return "\(g.strategy.label) · \(store.memberSummary(for: g).count) matched nodes"
            }
            return "Routing group"
        case .node(let id):
            if let n = store.state.node(by: id) {
                return "\(n.protocolBadge) · \(n.displayEndpoint)"
            }
            return "Single node"
        }
    }
}
