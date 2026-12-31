import SwiftUI
import AppKit
import Combine

struct LogsView: View {
    enum LogTab: String, CaseIterable, Identifiable {
        case core = "core.log"
        case error = "error.log"
        case access = "access.log"
        case config = "config.json"

        var id: String { rawValue }

        var label: String {
            switch self {
            case .core: return "Core Log"
            case .error: return "Error Log"
            case .access: return "Access Log"
            case .config: return "Generated Config"
            }
        }
    }

    @ObservedObject var store: GatewayStore
    @ObservedObject var preview: ConfigPreview
    @State private var tab: LogTab = .core
    @State private var contentText: String = ""
    @State private var filterText: String = ""
    @State private var validating = false
    @State private var validationResult: (ok: Bool, message: String)?

    private let refreshTimer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Logs & Config")
                    .font(.system(size: 18, weight: .semibold))
                Spacer()
                MagpiePillTabs(items: LogTab.allCases, selection: $tab, title: { $0.label }, compact: true)
                    .frame(width: 496)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .background(MagpiePalette.card)

            Divider().overlay(MagpiePalette.line)

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(MagpiePalette.fgMuted)
                    TextField("Filter lines…", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(MagpiePalette.card)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(MagpiePalette.line, lineWidth: 1))
                .frame(maxWidth: 260)

                Picker("Level", selection: Binding(
                    get: { store.state.settings.logLevel },
                    set: {
                        store.state.settings.logLevel = $0
                        if store.state.settings.proxyEnabled { store.applyRuntime() }
                    }
                )) {
                    Text("none").tag("none")
                    Text("error").tag("error")
                    Text("warning").tag("warning")
                    Text("info").tag("info")
                    Text("debug").tag("debug")
                }
                .frame(width: 130)

                Spacer()

                if tab == .config {
                    Button {
                        validating = true
                        Task {
                            defer { validating = false }
                            let result = await store.validateCurrentConfig()
                            validationResult = (result.ok, result.ok ? "Configuration OK (xray -test passed)" : result.output.trimmingCharacters(in: .whitespacesAndNewlines))
                        }
                    } label: {
                        Label(validating ? "Validating…" : "Validate (xray -test)", systemImage: "checkmark.shield")
                    }
                    .disabled(validating)
                    .buttonStyle(.borderedProminent)
                    .tint(MagpiePalette.accent)
                    .controlSize(.small)
                }

                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(displayedText, forType: .string)
                    store.showBanner("Copied \(tab.label) to clipboard.", isError: false)
                }
                .controlSize(.small)

                if tab != .config {
                    Button("Clear") {
                        store.runner.clearLogs()
                        reloadContent()
                    }
                    .controlSize(.small)
                }

                Button("Open Folder") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: store.runner.logDirectoryPath))
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            if let validation = validationResult, tab == .config {
                MagpieBannerView(message: validation.message, isError: !validation.ok) {
                    validationResult = nil
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }

            ScrollView {
                Text(displayedText.isEmpty ? "No output yet." : displayedText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(displayedText.isEmpty ? MagpiePalette.fgMuted : MagpiePalette.fg)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .background(MagpiePalette.card)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(MagpiePalette.line, lineWidth: 1))
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .background(MagpiePalette.bg)
        .onAppear { reloadContent() }
        .onChange(of: tab) { _ in reloadContent() }
        .onReceive(refreshTimer) { _ in
            if tab != .config { reloadContent() }
        }
    }

    private var displayedText: String {
        let base = tab == .config ? preview.json : contentText
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base
            .components(separatedBy: .newlines)
            .filter { $0.localizedCaseInsensitiveContains(q) }
            .joined(separator: "\n")
    }

    private func reloadContent() {
        if tab == .config {
            store.rebuildPreviewOnly()
        } else {
            contentText = store.runner.readLogFileNamed(tab.rawValue, maxBytes: 128 * 1024)
        }
    }
}
