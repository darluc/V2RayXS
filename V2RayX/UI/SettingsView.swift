import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: GatewayStore
    @ObservedObject var diagnostics: CoreDiagnostics

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Settings")
                    .font(.system(size: 18, weight: .semibold))

                // Inbound Ports & Network
                VStack(alignment: .leading, spacing: 8) {
                    MagpieSectionHeader(title: "Inbound Listeners")
                    MagpieCard(padding: 14) {
                        VStack(spacing: 12) {
                            settingRow("SOCKS5 Port", hint: "Default 1081") {
                                TextField("1081", value: $store.state.settings.socksPort, format: .number.grouping(.never))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, design: .monospaced))
                                    .frame(width: 90)
                            }
                            Divider().overlay(MagpiePalette.line)
                            settingRow("HTTP Port", hint: "Default 8001") {
                                TextField("8001", value: $store.state.settings.httpPort, format: .number.grouping(.never))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, design: .monospaced))
                                    .frame(width: 90)
                            }
                            Divider().overlay(MagpiePalette.line)
                            settingRow("UDP Support", hint: "Enable UDP forwarding on SOCKS5 inbound") {
                                Toggle("", isOn: $store.state.settings.udpSupport)
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .labelsHidden()
                            }
                            Divider().overlay(MagpiePalette.line)
                            settingRow("Allow LAN Connections", hint: "Bind listeners to 0.0.0.0 instead of 127.0.0.1") {
                                Toggle("", isOn: $store.state.settings.shareOverLan)
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .labelsHidden()
                            }
                            HStack {
                                Spacer()
                                Button("Apply Listener Changes") {
                                    if store.state.settings.proxyEnabled { store.applyRuntime() }
                                    store.showBanner("Applied listener settings.", isError: false)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(MagpiePalette.accent)
                                .controlSize(.small)
                            }
                        }
                    }
                }

                // TUN Mode & System Proxy
                VStack(alignment: .leading, spacing: 8) {
                    MagpieSectionHeader(title: "TUN & System Proxy")
                    MagpieCard(padding: 14) {
                        VStack(spacing: 12) {
                            settingRow(
                                "Use Native Xray TUN",
                                hint: store.coreSupportsNativeTun
                                    ? "Supported by current core (\(shortCoreVersion(from: store.coreVersionLine)))"
                                    : "Requires Xray-core ≥ 26.1.23"
                            ) {
                                Toggle("", isOn: $store.state.settings.useNativeXrayTun)
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .labelsHidden()
                                    .disabled(!store.coreSupportsNativeTun)
                            }
                            Divider().overlay(MagpiePalette.line)
                            settingRow("Restore System Proxy on Stop", hint: "Restore backed-up macOS proxy settings when disabling") {
                                Toggle("", isOn: $store.state.settings.restoreSystemProxyOnStop)
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .labelsHidden()
                            }
                            Divider().overlay(MagpiePalette.line)
                            settingRow("Observatory Probe URL", hint: "Used by Least Ping routing groups") {
                                TextField("https://www.gstatic.com/generate_204", text: $store.state.settings.observatoryProbeURL)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11, design: .monospaced))
                                    .frame(width: 280)
                            }
                            Divider().overlay(MagpiePalette.line)
                            settingRow("Observatory Interval", hint: "e.g. 30s, 1m") {
                                TextField("30s", text: $store.state.settings.observatoryProbeInterval)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, design: .monospaced))
                                    .frame(width: 90)
                            }
                        }
                    }
                }

                // Core & Privileged Helper
                VStack(alignment: .leading, spacing: 8) {
                    MagpieSectionHeader(title: "Core & Helper")
                    MagpieCard(padding: 14) {
                        VStack(spacing: 12) {
                            settingRow("Xray Core", hint: store.coreVersionLine.isEmpty ? "Unknown" : store.coreVersionLine) {
                                HStack(spacing: 8) {
                                    MagpieBadge(text: store.runner.verifiedUpdatePath == nil ? "Bundled" : "Official", tint: MagpiePalette.emerald, monospaced: false)
                                    Button(diagnostics.checkingCore ? "Checking…" : "Check for Updates") {
                                        store.checkCoreUpdate()
                                    }
                                    .disabled(diagnostics.checkingCore)
                                    .controlSize(.small)
                                }
                            }
                            Text(diagnostics.coreUpdateStatus)
                                .font(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Divider().overlay(MagpiePalette.line)
                            settingRow("Privileged Helper", hint: diagnostics.helperStatusMessage) {
                                HStack(spacing: 8) {
                                    StatusIndicatorDot(isActive: diagnostics.helperHealthy, isWarning: !diagnostics.helperHealthy)
                                    Button("Reinstall Helper") {
                                        _ = store.runner.ensureHelperInstalledInteractive(true)
                                        store.refreshDiagnostics()
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }

                // Appearance
                VStack(alignment: .leading, spacing: 8) {
                    MagpieSectionHeader(title: "Appearance")
                    MagpieCard(padding: 14) {
                        settingRow("Theme") {
                            MagpiePillTabs(
                                items: AppThemeMode.allCases,
                                selection: Binding(
                                    get: { store.state.settings.themeMode },
                                    set: { store.setThemeMode($0) }
                                ),
                                title: { $0.label },
                                compact: true
                            )
                            .frame(width: 240)
                        }
                    }
                }

                // Backup & Restore
                VStack(alignment: .leading, spacing: 8) {
                    MagpieSectionHeader(title: "Backup & About")
                    MagpieCard(padding: 14) {
                        VStack(spacing: 12) {
                            settingRow("V2RayXS Configuration Backup", hint: "Export or import Providers, Routing Groups, Profiles, and Settings as JSON") {
                                HStack(spacing: 8) {
                                    Button("Export…") { exportBackup() }.controlSize(.small)
                                    Button("Import…") { importBackup() }.controlSize(.small)
                                }
                            }
                            Divider().overlay(MagpiePalette.line)
                            settingRow("Version", hint: "V2RayXS \(appVersionString())") {
                                Button("Open Releases") {
                                    if let url = URL(string: "https://github.com/darluc/V2RayXS/releases/latest") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(MagpiePalette.bg)
    }

    private func settingRow<C: View>(_ title: String, hint: String? = nil, @ViewBuilder control: () -> C) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let hint = hint {
                    Text(hint).font(.system(size: 11)).foregroundStyle(MagpiePalette.fgMuted)
                }
            }
            Spacer()
            control()
        }
    }

    private func exportBackup() {
        guard let data = store.exportBackupData() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "v2rayxs-backup.json"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
                store.showBanner("Exported backup to \(url.lastPathComponent).", isError: false)
            } catch {
                store.showBanner("Export failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            _ = store.importBackupData(data)
        }
    }

    private func appVersionString() -> String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "2"
        return "\(short) (\(build))"
    }
}
