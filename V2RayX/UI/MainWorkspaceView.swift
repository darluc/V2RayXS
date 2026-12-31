import SwiftUI

enum MainNavSection: String, CaseIterable, Identifiable {
    case gateway
    case providers
    case routing
    case logs
    case settings

    var id: String { rawValue }

    var label: String {
        switch self {
        case .gateway: return "Gateway"
        case .providers: return "Providers"
        case .routing: return "Routing"
        case .logs: return "Logs"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .gateway: return "point.3.connected.trianglepath.dotted"
        case .providers: return "square.stack.3d.up"
        case .routing: return "arrow.triangle.branch"
        case .logs: return "doc.plaintext"
        case .settings: return "gearshape"
        }
    }
}

struct MainWorkspaceView: View {
    @ObservedObject var store: GatewayStore
    @Binding var selection: MainNavSection

    var body: some View {
        HStack(spacing: 0) {
            // Magpie-Style Left Navigation Rail
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(MagpiePalette.accent)
                                .frame(width: 26, height: 26)
                            Image(systemName: "network")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            Text("V2RayXS")
                                .font(.system(size: 14, weight: .bold))
                            Text("Gateway 2.0")
                                .font(.system(size: 10))
                                .foregroundStyle(MagpiePalette.fgMuted)
                        }
                    }

                    // Live engine status pill
                    RuntimePill(runtime: store.runtime, mode: store.state.settings.proxyMode)
                }
                .padding(.horizontal, 14)
                .padding(.top, 38)
                .padding(.bottom, 14)

                Divider().overlay(MagpiePalette.line)

                VStack(spacing: 3) {
                    ForEach(MainNavSection.allCases) { item in
                        let active = (selection == item)
                        Button {
                            selection = item
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: item.systemImage)
                                    .font(.system(size: 12, weight: .medium))
                                    .frame(width: 18)
                                Text(item.label)
                                    .font(.system(size: 13, weight: active ? .semibold : .medium))
                                Spacer()
                                if item == .providers {
                                    Text("\(store.state.allNodes().count)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(MagpiePalette.fgMuted)
                                } else if item == .routing {
                                    Text("\(store.state.routingGroups.count)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(MagpiePalette.fgMuted)
                                }
                            }
                            .foregroundStyle(active ? MagpiePalette.accent : MagpiePalette.fgSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(active ? MagpiePalette.accent.opacity(0.11) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)

                Spacer()

                Divider().overlay(MagpiePalette.line)

                VStack(alignment: .leading, spacing: 4) {
                    Text(shortCoreVersion(from: store.coreVersionLine))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(MagpiePalette.fgSecondary)
                    Text("SOCKS :\(String(store.state.settings.socksPort)) · HTTP :\(String(store.state.settings.httpPort))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(MagpiePalette.fgMuted)
                }
                .padding(12)
            }
            .frame(width: 196)
            .background(MagpiePalette.card)

            Divider().overlay(MagpiePalette.line)

            // Main Content Area
            VStack(spacing: 0) {
                WorkspaceBanner(state: store.banner)

                Group {
                    switch selection {
                    case .gateway:
                        GatewayView(store: store, runtime: store.runtime, activity: store.activity) { next in
                            selection = next
                        }
                    case .providers:
                        ProvidersView(store: store, activity: store.activity)
                    case .routing:
                        RoutingView(store: store)
                    case .logs:
                        LogsView(store: store, preview: store.preview)
                    case .settings:
                        SettingsView(store: store, diagnostics: store.diagnostics)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(MagpiePalette.bg)
        }
        .frame(minWidth: 840, minHeight: 540)
        .ignoresSafeArea(.container, edges: .top)
    }
}

private struct RuntimePill: View {
    @ObservedObject var runtime: RuntimeStatus
    let mode: ProxyModeChoice

    var body: some View {
        HStack(spacing: 6) {
            StatusIndicatorDot(isActive: runtime.isCoreRunning, size: 6)
            Text(runtime.isCoreRunning ? "Running · \(mode.label)" : "Stopped")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(runtime.isCoreRunning ? MagpiePalette.emerald : MagpiePalette.fgSecondary)
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(MagpiePalette.subtle)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct WorkspaceBanner: View {
    @ObservedObject var state: BannerState

    var body: some View {
        if let banner = state.message {
            MagpieBannerView(message: banner.text, isError: banner.isError) {
                state.message = nil
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 2)
            .background(MagpiePalette.bg)
        }
    }
}
