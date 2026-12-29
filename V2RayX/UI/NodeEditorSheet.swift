import SwiftUI

struct NodeEditorSheet: View {
    enum EditorTab: String, CaseIterable, Identifiable {
        case structured
        case rawJSON
        var id: String { rawValue }
        var label: String {
            switch self {
            case .structured: return "Structured"
            case .rawJSON: return "Raw Outbound JSON"
            }
        }
    }

    let originalNode: ProxyNode?
    let onSave: (ProxyNode) -> Void
    let onCancel: () -> Void

    @State private var tab: EditorTab = .structured
    @State private var name: String = ""
    @State private var cfg: StructuredNodeConfig = StructuredNodeConfig()
    @State private var rawJSON: String = "{\n  \"protocol\": \"vless\",\n  \"settings\": {\n    \"address\": \"example.com\",\n    \"port\": 443,\n    \"id\": \"\",\n    \"encryption\": \"none\"\n  },\n  \"streamSettings\": {\n    \"network\": \"tcp\",\n    \"security\": \"none\"\n  }\n}"
    @State private var errorMessage: String?

    init(node: ProxyNode?, onSave: @escaping (ProxyNode) -> Void, onCancel: @escaping () -> Void) {
        self.originalNode = node
        self.onSave = onSave
        self.onCancel = onCancel
        if let node = node {
            _name = State(initialValue: node.name)
            switch node.payload {
            case .structured(let config):
                _cfg = State(initialValue: config)
                _rawJSON = State(initialValue: NodeLinkImporter.exportOutboundJSON(for: node))
                _tab = State(initialValue: .structured)
            case .rawOutboundJSON(let json):
                _rawJSON = State(initialValue: json)
                _tab = State(initialValue: .rawJSON)
            case .fullConfigFile(let path):
                _rawJSON = State(initialValue: path)
                _tab = State(initialValue: .rawJSON)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(originalNode == nil ? "New Node" : "Edit Node")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                if !(originalNode?.isFullConfigFile ?? false) {
                    MagpiePillTabs(
                        items: EditorTab.allCases,
                        selection: $tab,
                        title: { $0.label },
                        compact: true
                    )
                    .frame(width: 272)
                }
            }
            .padding(16)
            .background(MagpiePalette.card)

            Divider().overlay(MagpiePalette.line)

            if let errorMessage = errorMessage {
                MagpieBannerView(message: errorMessage, isError: true) {
                    self.errorMessage = nil
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }

            if originalNode?.isFullConfigFile == true {
                Form {
                    TextField("Display Name", text: $name)
                    TextField("Config File Path", text: $rawJSON)
                        .font(.system(size: 12, design: .monospaced))
                }
                .formStyle(.grouped)
            } else if tab == .structured {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        MagpieCard {
                            VStack(spacing: 10) {
                                editorRow("Name") {
                                    TextField("e.g. Tokyo REALITY", text: $name)
                                        .textFieldStyle(.roundedBorder)
                                }
                                editorRow("Protocol") {
                                    Picker("", selection: $cfg.proto) {
                                        ForEach(OutboundProtocolKind.allCases) { p in
                                            Text(p.displayName).tag(p)
                                        }
                                    }
                                    .labelsHidden()
                                }
                                editorRow("Address & Port") {
                                    HStack(spacing: 8) {
                                        TextField("example.com", text: $cfg.address)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.system(size: 12, design: .monospaced))
                                        TextField("443", value: $cfg.port, format: .number.grouping(.never))
                                            .textFieldStyle(.roundedBorder)
                                            .font(.system(size: 12, design: .monospaced))
                                            .frame(width: 76)
                                    }
                                }
                                protocolCredentialsFields
                            }
                        }

                        MagpieCard {
                            VStack(spacing: 10) {
                                editorRow("Transport") {
                                    Picker("", selection: $cfg.network) {
                                        ForEach(TransportKind.modernCases) { t in
                                            Text(t.label).tag(t)
                                        }
                                    }
                                    .labelsHidden()
                                }
                                transportFields
                            }
                        }

                        MagpieCard {
                            VStack(spacing: 10) {
                                editorRow("Security") {
                                    Picker("", selection: $cfg.security) {
                                        ForEach(StreamSecurityKind.allCases) { s in
                                            Text(s.label).tag(s)
                                        }
                                    }
                                    .labelsHidden()
                                }
                                securityFields
                            }
                        }

                        MagpieCard {
                            VStack(spacing: 10) {
                                editorRow("TCP Fast Open") {
                                    Toggle("", isOn: $cfg.tcpFastOpen).labelsHidden()
                                }
                                editorRow("Mux") {
                                    HStack(spacing: 8) {
                                        Toggle("Enable", isOn: $cfg.muxEnabled)
                                        if cfg.muxEnabled {
                                            TextField("8", value: $cfg.muxConcurrency, format: .number.grouping(.never))
                                                .textFieldStyle(.roundedBorder)
                                                .frame(width: 60)
                                        }
                                        Spacer()
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Flat Xray v26.12.22 outbound JSON (legacy vnext/servers will be normalized at runtime).")
                        .font(.system(size: 11))
                        .foregroundStyle(MagpiePalette.fgSecondary)
                    TextEditor(text: $rawJSON)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(6)
                        .background(MagpiePalette.card)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(MagpiePalette.line, lineWidth: 1))
                }
                .padding(16)
            }

            Divider().overlay(MagpiePalette.line)

            HStack {
                if !(originalNode?.isFullConfigFile ?? false), tab == .structured {
                    Button("Preview JSON") {
                        let tmp = ProxyNode(id: originalNode?.id ?? UUID(), name: name.isEmpty ? "node" : name, payload: .structured(cfg))
                        rawJSON = NodeLinkImporter.exportOutboundJSON(for: tmp)
                        tab = .rawJSON
                    }
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .tint(MagpiePalette.accent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
            .background(MagpiePalette.card)
        }
        .frame(width: 620, height: 610)
        .background(MagpiePalette.bg)
    }

    @ViewBuilder
    private var protocolCredentialsFields: some View {
        switch cfg.proto {
        case .vless:
            editorRow("UUID") {
                TextField("UUID", text: $cfg.userID)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
            editorRow("Flow") {
                Picker("", selection: $cfg.vlessFlow) {
                    Text("None").tag("")
                    Text("xtls-rprx-vision").tag("xtls-rprx-vision")
                    Text("xtls-rprx-vision-udp443").tag("xtls-rprx-vision-udp443")
                }
                .labelsHidden()
            }
            editorRow("Encryption") {
                TextField("none or mlkem768x25519plus…", text: $cfg.vlessEncryption)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
        case .vmess:
            editorRow("UUID") {
                TextField("UUID", text: $cfg.userID)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
            editorRow("Cipher") {
                Picker("", selection: $cfg.vmessSecurity) {
                    ForEach(StructuredNodeConfig.vmessSecurityOptions, id: \.self) { sec in
                        Text(sec).tag(sec)
                    }
                }
                .labelsHidden()
            }
        case .trojan:
            editorRow("Password") {
                SecureField("Password", text: $cfg.password)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
        case .shadowsocks:
            editorRow("Method") {
                Picker("", selection: $cfg.ssMethod) {
                    ForEach(StructuredNodeConfig.supportedSSCiphers, id: \.self) { method in
                        Text(method).tag(method)
                    }
                }
                .labelsHidden()
            }
            editorRow("Password") {
                SecureField("Password / Base64 Key", text: $cfg.password)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
        case .socks, .http:
            editorRow("Username") {
                TextField("Optional", text: $cfg.proxyUsername)
                    .textFieldStyle(.roundedBorder)
            }
            editorRow("Password") {
                SecureField("Optional", text: $cfg.password)
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    @ViewBuilder
    private var transportFields: some View {
        switch cfg.network {
        case .tcp:
            editorRow("Header Type") {
                Picker("", selection: $cfg.tcpHeaderType) {
                    Text("none").tag("none")
                    Text("http").tag("http")
                }
                .labelsHidden()
            }
            if cfg.tcpHeaderType == "http" {
                editorRow("HTTP Header JSON") {
                    TextEditor(text: $cfg.tcpHeaderJSON)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: 68)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(MagpiePalette.line, lineWidth: 1))
                }
            }
        case .xhttp:
            editorRow("Path") {
                TextField("/", text: $cfg.xhttpPath)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
            editorRow("Host") {
                TextField("Optional host", text: $cfg.xhttpHost)
                    .textFieldStyle(.roundedBorder)
            }
            editorRow("Mode") {
                Picker("", selection: $cfg.xhttpMode) {
                    ForEach(StructuredNodeConfig.xhttpModeOptions, id: \.self) { m in
                        Text(m).tag(m)
                    }
                }
                .labelsHidden()
            }
        case .ws:
            editorRow("Path") {
                TextField("/", text: $cfg.wsPath)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
            editorRow("Host Header") {
                TextField("Optional host", text: $cfg.wsHost)
                    .textFieldStyle(.roundedBorder)
            }
        case .httpupgrade:
            editorRow("Path") {
                TextField("/", text: $cfg.httpUpgradePath)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
            editorRow("Host") {
                TextField("Optional host", text: $cfg.httpUpgradeHost)
                    .textFieldStyle(.roundedBorder)
            }
        case .grpc:
            editorRow("Service Name") {
                TextField("ServiceName", text: $cfg.grpcServiceName)
                    .textFieldStyle(.roundedBorder)
            }
            editorRow("Authority") {
                TextField("Optional authority", text: $cfg.grpcAuthority)
                    .textFieldStyle(.roundedBorder)
            }
            editorRow("Multi Mode") {
                Toggle("", isOn: $cfg.grpcMultiMode).labelsHidden()
            }
        case .kcp:
            editorRow("MTU / TTI") {
                HStack(spacing: 8) {
                    TextField("1350", value: $cfg.kcpMTU, format: .number).textFieldStyle(.roundedBorder).frame(width: 72)
                    TextField("20", value: $cfg.kcpTTI, format: .number).textFieldStyle(.roundedBorder).frame(width: 64)
                    Toggle("Congestion", isOn: $cfg.kcpCongestion)
                    Spacer()
                }
            }
            editorRow("Up / Down Mbps") {
                HStack(spacing: 8) {
                    TextField("5", value: $cfg.kcpUplinkCapacity, format: .number).textFieldStyle(.roundedBorder).frame(width: 64)
                    TextField("20", value: $cfg.kcpDownlinkCapacity, format: .number).textFieldStyle(.roundedBorder).frame(width: 64)
                    Spacer()
                }
            }
        case .http, .quic:
            Text("Legacy HTTP/QUIC transport is removed in Xray 26.x. Switch to XHTTP.")
                .font(.system(size: 11))
                .foregroundStyle(MagpiePalette.amber)
        }
    }

    @ViewBuilder
    private var securityFields: some View {
        switch cfg.security {
        case .none:
            Text("Note: Xray 26.12.22 prohibits plaintext VLESS to public addresses unless TLS, REALITY, or VLESS Encryption is enabled.")
                .font(.system(size: 11))
                .foregroundStyle(MagpiePalette.fgMuted)
        case .tls:
            editorRow("SNI / Server Name") {
                TextField("example.com", text: $cfg.serverName)
                    .textFieldStyle(.roundedBorder)
            }
            editorRow("Fingerprint") {
                Picker("", selection: $cfg.fingerprint) {
                    ForEach(StructuredNodeConfig.fingerprintOptions, id: \.self) { fp in
                        Text(fp).tag(fp)
                    }
                }
                .labelsHidden()
            }
            editorRow("ALPN") {
                TextField("h2,http/1.1", text: $cfg.alpn)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
            editorRow("Pin Cert SHA-256") {
                TextField("Optional pinnedPeerCertSha256", text: $cfg.pinnedPeerCertSha256)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
            }
            editorRow("Verify Peer Name") {
                TextField("Optional verifyPeerCertByName", text: $cfg.verifyPeerCertByName)
                    .textFieldStyle(.roundedBorder)
            }
            editorRow("Legacy AllowInsecure") {
                HStack {
                    Toggle("Auto-pin cert SHA-256 on Xray ≥26.3.27", isOn: $cfg.allowInsecure)
                        .font(.system(size: 11))
                    Spacer()
                }
            }
        case .reality:
            editorRow("SNI / Server Name") {
                TextField("www.cloudflare.com", text: $cfg.serverName)
                    .textFieldStyle(.roundedBorder)
            }
            editorRow("Fingerprint") {
                Picker("", selection: $cfg.fingerprint) {
                    ForEach(StructuredNodeConfig.fingerprintOptions, id: \.self) { fp in
                        Text(fp).tag(fp)
                    }
                }
                .labelsHidden()
            }
            editorRow("Public Key (pbk)") {
                TextField("Server X25519 public key", text: $cfg.realityPublicKey)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
            }
            editorRow("Short ID (sid)") {
                TextField("Optional hex shortId", text: $cfg.realityShortId)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
            }
            editorRow("SpiderX (spx)") {
                TextField("/", text: $cfg.realitySpiderX)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
            }
        }
    }

    private func editorRow<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(MagpiePalette.fgSecondary)
                .frame(width: 136, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func save() {
        let finalName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        if originalNode?.isFullConfigFile == true {
            let path = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else {
                errorMessage = "Config file path cannot be empty."
                return
            }
            let node = ProxyNode(id: originalNode?.id ?? UUID(), name: finalName.isEmpty ? URL(fileURLWithPath: path).lastPathComponent : finalName, payload: .fullConfigFile(path))
            onSave(node)
            return
        }

        if tab == .structured {
            if cfg.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || cfg.port <= 0 || cfg.port > 65535 {
                errorMessage = "Please enter a valid server address and port (1–65535)."
                return
            }
            if cfg.proto == .vless {
                let enc = cfg.vlessEncryption.trimmingCharacters(in: .whitespacesAndNewlines)
                if !enc.isEmpty && enc != "none" && !enc.hasPrefix("mlkem768x25519plus") {
                    errorMessage = "VLESS encryption must be 'none' or start with 'mlkem768x25519plus'."
                    return
                }
            }
            let displayName = finalName.isEmpty ? "\(cfg.address):\(cfg.port)" : finalName
            let node = ProxyNode(id: originalNode?.id ?? UUID(), name: displayName, payload: .structured(cfg), latencyMs: originalNode?.latencyMs)
            onSave(node)
        } else {
            guard let data = rawJSON.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
                errorMessage = "Raw outbound JSON must be a valid JSON object."
                return
            }
            let displayName = finalName.isEmpty ? "Custom Outbound" : finalName
            let node = ProxyNode(id: originalNode?.id ?? UUID(), name: displayName, payload: .rawOutboundJSON(rawJSON), latencyMs: originalNode?.latencyMs)
            onSave(node)
        }
    }
}
