import Foundation

// MARK: - Core Settings Enums

enum AppThemeMode: String, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

enum ProxyModeChoice: String, Codable, CaseIterable, Identifiable {
    case manual
    case pac
    case global
    case tun

    var id: String { rawValue }

    var label: String {
        switch self {
        case .manual: return "Manual"
        case .pac: return "PAC"
        case .global: return "Global"
        case .tun: return "TUN"
        }
    }

    var shortHint: String {
        switch self {
        case .manual: return "Local listeners only"
        case .pac: return "System PAC auto-routing"
        case .global: return "System HTTP & SOCKS proxy"
        case .tun: return "Virtual network interface"
        }
    }

    var vxMode: VXProxyMode {
        switch self {
        case .pac: return .PAC
        case .global: return .global
        case .manual: return .manual
        case .tun: return .TUN
        }
    }

    init(vxMode: VXProxyMode) {
        switch vxMode {
        case .PAC: self = .pac
        case .global: self = .global
        case .manual: self = .manual
        case .TUN: self = .tun
        @unknown default: self = .manual
        }
    }
}

enum OutboundProtocolKind: String, Codable, CaseIterable, Identifiable {
    case vless
    case vmess
    case trojan
    case shadowsocks
    case socks
    case http

    var id: String { rawValue }

    var label: String {
        switch self {
        case .vless: return "VLESS"
        case .vmess: return "VMess"
        case .trojan: return "Trojan"
        case .shadowsocks: return "SS"
        case .socks: return "SOCKS"
        case .http: return "HTTP"
        }
    }

    var displayName: String {
        switch self {
        case .vless: return "VLESS"
        case .vmess: return "VMess"
        case .trojan: return "Trojan"
        case .shadowsocks: return "Shadowsocks"
        case .socks: return "SOCKS5"
        case .http: return "HTTP Proxy"
        }
    }
}

enum TransportKind: String, Codable, CaseIterable, Identifiable {
    case tcp
    case xhttp
    case ws
    case grpc
    case httpupgrade
    case kcp
    case http
    case quic

    var id: String { rawValue }

    static var modernCases: [TransportKind] {
        [.tcp, .xhttp, .ws, .grpc, .httpupgrade, .kcp]
    }

    var label: String {
        switch self {
        case .tcp: return "TCP"
        case .xhttp: return "XHTTP"
        case .ws: return "WS"
        case .grpc: return "gRPC"
        case .httpupgrade: return "Upgrade"
        case .kcp: return "mKCP"
        case .http: return "H2*"
        case .quic: return "QUIC*"
        }
    }

    var isLegacyRemoved: Bool {
        self == .http || self == .quic
    }
}

enum StreamSecurityKind: String, Codable, CaseIterable, Identifiable {
    case none
    case tls
    case reality

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "None"
        case .tls: return "TLS"
        case .reality: return "REALITY"
        }
    }
}

// MARK: - Provider & Node Models

enum ProviderKind: String, Codable, CaseIterable, Identifiable {
    case manual
    case subscription
    case customConfigFiles

    var id: String { rawValue }

    var label: String {
        switch self {
        case .manual: return "Manual"
        case .subscription: return "Subscription"
        case .customConfigFiles: return "Config Files"
        }
    }

    var systemImage: String {
        switch self {
        case .manual: return "square.stack.3d.up"
        case .subscription: return "arrow.triangle.2.circlepath"
        case .customConfigFiles: return "doc.text"
        }
    }
}

struct StructuredNodeConfig: Codable, Hashable {
    var proto: OutboundProtocolKind = .vless
    var address: String = "example.com"
    var port: Int = 443
    var level: Int = 0
    var sendThrough: String = "0.0.0.0"

    // Credentials
    var userID: String = UUID().uuidString.lowercased()
    var vlessEncryption: String = "none"
    var vlessFlow: String = ""
    var vmessSecurity: String = "auto"
    var password: String = ""
    var ssMethod: String = "2022-blake3-aes-128-gcm"
    var proxyUsername: String = ""

    // Transport
    var network: TransportKind = .tcp
    var tcpHeaderType: String = "none"
    var tcpHeaderJSON: String = "{\"type\": \"none\"}"
    var wsPath: String = "/"
    var wsHost: String = ""
    var wsHeaders: [String: String] = [:]
    var xhttpPath: String = "/"
    var xhttpHost: String = ""
    var xhttpMode: String = "auto"
    var xhttpExtraJSON: String = ""
    var httpUpgradePath: String = "/"
    var httpUpgradeHost: String = ""
    var grpcServiceName: String = ""
    var grpcAuthority: String = ""
    var grpcMultiMode: Bool = false
    var kcpMTU: Int = 1350
    var kcpTTI: Int = 20
    var kcpUplinkCapacity: Int = 5
    var kcpDownlinkCapacity: Int = 20
    var kcpCongestion: Bool = false
    var kcpReadBufferSize: Int = 1
    var kcpWriteBufferSize: Int = 1

    // Security
    var security: StreamSecurityKind = .none
    var serverName: String = ""
    var alpn: String = "http/1.1"
    var fingerprint: String = "chrome"
    var allowInsecure: Bool = false
    var allowInsecureCiphers: Bool = false
    var pinnedPeerCertSha256: String = ""
    var verifyPeerCertByName: String = ""
    var echConfigList: String = ""

    // REALITY
    var realityPublicKey: String = ""
    var realityShortId: String = ""
    var realitySpiderX: String = ""
    var realityMLDSA65Verify: String = ""

    // Advanced stream / mux
    var finalmaskJSON: String = ""
    var tcpFastOpen: Bool = false
    var muxEnabled: Bool = false
    var muxConcurrency: Int = 8

    static let supportedSSCiphers: [String] = [
        "2022-blake3-aes-128-gcm",
        "2022-blake3-aes-256-gcm",
        "2022-blake3-chacha20-poly1305",
        "aes-256-gcm",
        "aes-128-gcm",
        "chacha20-ietf-poly1305",
        "chacha20-poly1305",
        "xchacha20-ietf-poly1305",
        "xchacha20-poly1305",
        "aes-256-cfb",
        "aes-128-cfb",
        "chacha20",
        "chacha20-ietf",
        "none",
        "plain"
    ]

    static let vlessFlowOptions: [String] = [
        "",
        "xtls-rprx-vision",
        "xtls-rprx-vision-udp443"
    ]

    static let vmessSecurityOptions: [String] = [
        "auto",
        "aes-128-gcm",
        "chacha20-poly1305",
        "none"
    ]

    static let xhttpModeOptions: [String] = [
        "auto",
        "packet-up",
        "stream-up",
        "stream-one"
    ]

    static let fingerprintOptions: [String] = [
        "chrome",
        "firefox",
        "safari",
        "ios",
        "android",
        "edge",
        "360",
        "qq",
        "random",
        "randomized"
    ]
}

enum NodePayload: Codable, Hashable {
    case structured(StructuredNodeConfig)
    case rawOutboundJSON(String)
    case fullConfigFile(String)

    private enum CodingKeys: String, CodingKey {
        case type
        case structured
        case rawOutboundJSON
        case fullConfigFile
    }

    private enum PayloadType: String, Codable {
        case structured
        case rawOutboundJSON
        case fullConfigFile
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(PayloadType.self, forKey: .type)
        switch kind {
        case .structured:
            self = .structured(try container.decode(StructuredNodeConfig.self, forKey: .structured))
        case .rawOutboundJSON:
            self = .rawOutboundJSON(try container.decode(String.self, forKey: .rawOutboundJSON))
        case .fullConfigFile:
            self = .fullConfigFile(try container.decode(String.self, forKey: .fullConfigFile))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .structured(let cfg):
            try container.encode(PayloadType.structured, forKey: .type)
            try container.encode(cfg, forKey: .structured)
        case .rawOutboundJSON(let json):
            try container.encode(PayloadType.rawOutboundJSON, forKey: .type)
            try container.encode(json, forKey: .rawOutboundJSON)
        case .fullConfigFile(let path):
            try container.encode(PayloadType.fullConfigFile, forKey: .type)
            try container.encode(path, forKey: .fullConfigFile)
        }
    }
}

struct ProxyNode: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var payload: NodePayload
    var latencyMs: Int?

    var protocolBadge: String {
        switch payload {
        case .structured(let cfg):
            return cfg.proto.label
        case .rawOutboundJSON(let json):
            if let data = json.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let proto = obj["protocol"] as? String, !proto.isEmpty {
                return OutboundProtocolKind(rawValue: proto.lowercased())?.label ?? proto.uppercased()
            }
            return "JSON"
        case .fullConfigFile:
            return "CONFIG"
        }
    }

    var transportBadge: String? {
        switch payload {
        case .structured(let cfg):
            return cfg.network.label
        case .rawOutboundJSON(let json):
            if let data = json.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let stream = obj["streamSettings"] as? [String: Any],
               let net = stream["network"] as? String, !net.isEmpty {
                return TransportKind(rawValue: net.lowercased())?.label ?? net.uppercased()
            }
            return nil
        case .fullConfigFile:
            return nil
        }
    }

    var securityBadge: String? {
        switch payload {
        case .structured(let cfg):
            return cfg.security == .none ? nil : cfg.security.label
        case .rawOutboundJSON(let json):
            if let data = json.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let stream = obj["streamSettings"] as? [String: Any],
               let sec = stream["security"] as? String, sec != "none", !sec.isEmpty {
                return sec.uppercased()
            }
            return nil
        case .fullConfigFile:
            return nil
        }
    }

    var endpoint: (host: String, port: Int)? {
        switch payload {
        case .structured(let cfg):
            guard !cfg.address.isEmpty, cfg.port > 0 else { return nil }
            return (cfg.address, cfg.port)
        case .rawOutboundJSON(let json):
            guard let data = json.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let settings = obj["settings"] as? [String: Any] else { return nil }
            if let host = settings["address"] as? String, let port = settings["port"] as? Int, !host.isEmpty, port > 0 {
                return (host, port)
            }
            if let vnext = settings["vnext"] as? [[String: Any]], let first = vnext.first,
               let host = first["address"] as? String, let port = first["port"] as? Int, !host.isEmpty, port > 0 {
                return (host, port)
            }
            if let servers = settings["servers"] as? [[String: Any]], let first = servers.first,
               let host = first["address"] as? String, let port = first["port"] as? Int, !host.isEmpty, port > 0 {
                return (host, port)
            }
            return nil
        case .fullConfigFile:
            return nil
        }
    }

    var displayEndpoint: String {
        switch payload {
        case .fullConfigFile(let path):
            return URL(fileURLWithPath: path).lastPathComponent
        default:
            if let ep = endpoint {
                return "\(ep.host):\(ep.port)"
            }
            return "custom outbound"
        }
    }

    var isFullConfigFile: Bool {
        if case .fullConfigFile = payload { return true }
        return false
    }
}

struct Provider: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var kind: ProviderKind
    var subscriptionURL: String?
    var isEnabled: Bool = true
    var autoUpdateOnLaunch: Bool = true
    var updatedAt: Date?
    var lastUpdateError: String?
    var nodes: [ProxyNode] = []
}

// MARK: - Routing Groups & Rules

enum RoutingGroupStrategy: String, Codable, CaseIterable, Identifiable {
    case leastPing
    case roundRobin
    case random
    case manualPin

    var id: String { rawValue }

    var label: String {
        switch self {
        case .leastPing: return "Least Ping"
        case .roundRobin: return "Round Robin"
        case .random: return "Random"
        case .manualPin: return "Manual Pin"
        }
    }

    var description: String {
        switch self {
        case .leastPing: return "Automatically picks the fastest healthy node via Xray Observatory."
        case .roundRobin: return "Rotates requests evenly across matching nodes."
        case .random: return "Distributes connections randomly across matching nodes."
        case .manualPin: return "Always routes through one pinned node in this group."
        }
    }
}

struct RoutingGroup: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var slug: String
    var strategy: RoutingGroupStrategy = .leastPing
    var includeAllProviders: Bool = true
    var providerIDs: [UUID] = []
    var nameFilter: String = ""
    var explicitNodeIDs: [UUID] = []
    var pinnedNodeID: UUID?
    var fallbackNodeID: UUID?

    var displayHandle: String {
        "group/\(slug.isEmpty ? "group" : slug)"
    }

    static func makeSlug(from name: String) -> String {
        let lower = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = lower.map { ch -> Character in
            if ch.isASCII && (ch.isLetter || ch.isNumber) { return ch }
            return "-"
        }
        let collapsed = String(allowed)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return collapsed.isEmpty ? "group" : collapsed
    }
}

enum RoutingTarget: Codable, Hashable {
    case main
    case direct
    case block
    case group(UUID)
    case node(UUID)

    private enum CodingKeys: String, CodingKey {
        case kind
        case id
    }

    private enum Kind: String, Codable {
        case main, direct, block, group, node
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .main: self = .main
        case .direct: self = .direct
        case .block: self = .block
        case .group: self = .group(try container.decode(UUID.self, forKey: .id))
        case .node: self = .node(try container.decode(UUID.self, forKey: .id))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .main:
            try container.encode(Kind.main, forKey: .kind)
        case .direct:
            try container.encode(Kind.direct, forKey: .kind)
        case .block:
            try container.encode(Kind.block, forKey: .kind)
        case .group(let id):
            try container.encode(Kind.group, forKey: .kind)
            try container.encode(id, forKey: .id)
        case .node(let id):
            try container.encode(Kind.node, forKey: .kind)
            try container.encode(id, forKey: .id)
        }
    }
}

struct RoutingRule: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String = ""
    var isEnabled: Bool = true
    var domains: [String] = []
    var ips: [String] = []
    var processes: [String] = []
    var port: String = ""
    var network: String = ""
    var inboundTags: [String] = []
    var protocols: [String] = []
    var target: RoutingTarget = .main

    private enum CodingKeys: String, CodingKey {
        case id, name, isEnabled, domains, ips, processes, port, network, inboundTags, protocols, target
    }

    init(
        id: UUID = UUID(),
        name: String = "",
        isEnabled: Bool = true,
        domains: [String] = [],
        ips: [String] = [],
        processes: [String] = [],
        port: String = "",
        network: String = "",
        inboundTags: [String] = [],
        protocols: [String] = [],
        target: RoutingTarget = .main
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.domains = domains
        self.ips = ips
        self.processes = processes
        self.port = port
        self.network = network
        self.inboundTags = inboundTags
        self.protocols = protocols
        self.target = target
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.domains = try container.decodeIfPresent([String].self, forKey: .domains) ?? []
        self.ips = try container.decodeIfPresent([String].self, forKey: .ips) ?? []
        self.processes = try container.decodeIfPresent([String].self, forKey: .processes) ?? []
        self.port = try container.decodeIfPresent(String.self, forKey: .port) ?? ""
        self.network = try container.decodeIfPresent(String.self, forKey: .network) ?? ""
        self.inboundTags = try container.decodeIfPresent([String].self, forKey: .inboundTags) ?? []
        self.protocols = try container.decodeIfPresent([String].self, forKey: .protocols) ?? []
        self.target = try container.decodeIfPresent(RoutingTarget.self, forKey: .target) ?? .main
    }

    var summary: String {
        var parts: [String] = []
        if !processes.isEmpty {
            parts.append("proc(\(processes.count))")
        }
        if !domains.isEmpty {
            parts.append("domain(\(domains.count))")
        }
        if !ips.isEmpty {
            parts.append("ip(\(ips.count))")
        }
        if !port.isEmpty {
            parts.append("port:\(port)")
        }
        if !network.isEmpty {
            parts.append(network)
        }
        if !inboundTags.isEmpty {
            parts.append("in:\(inboundTags.joined(separator: ","))")
        }
        if !protocols.isEmpty {
            parts.append("proto:\(protocols.joined(separator: ","))")
        }
        return parts.isEmpty ? "All unmatched traffic" : parts.joined(separator: " · ")
    }
}

struct RoutingProfile: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var isBuiltIn: Bool = false
    var domainStrategy: String = "IPIfNonMatch"
    var rules: [RoutingRule] = []
    var finalTarget: RoutingTarget = .main

    static let builtInBypassID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    static let builtInGlobalID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    static let builtInDirectID = UUID(uuidString: "00000000-0000-4000-8000-000000000003")!

    static func defaultBuiltIns() -> [RoutingProfile] {
        let bypass = RoutingProfile(
            id: builtInBypassID,
            name: "Bypass CN & Private & Apple",
            isBuiltIn: true,
            domainStrategy: "IPIfNonMatch",
            rules: [
                RoutingRule(
                    name: "Local & Apple & CN Domains",
                    domains: [
                        "localhost",
                        "domain:me.com",
                        "domain:lookup-api.apple.com",
                        "domain:icloud-content.com",
                        "domain:icloud.com",
                        "domain:cdn-apple.com",
                        "domain:apple-cloudkit.com",
                        "domain:apple.com",
                        "domain:apple.co",
                        "domain:aaplimg.com",
                        "domain:guzzoni.apple.com",
                        "geosite:cn"
                    ],
                    target: .direct
                ),
                RoutingRule(
                    name: "Private & CN IP Ranges",
                    ips: ["geoip:private", "geoip:cn"],
                    target: .direct
                )
            ],
            finalTarget: .main
        )

        let global = RoutingProfile(
            id: builtInGlobalID,
            name: "Global Proxy",
            isBuiltIn: true,
            domainStrategy: "AsIs",
            rules: [],
            finalTarget: .main
        )

        let direct = RoutingProfile(
            id: builtInDirectID,
            name: "Direct All",
            isBuiltIn: true,
            domainStrategy: "AsIs",
            rules: [],
            finalTarget: .direct
        )

        return [bypass, global, direct]
    }
}

enum PrimaryTargetSelection: Codable, Hashable {
    case node(UUID)
    case group(UUID)

    private enum CodingKeys: String, CodingKey {
        case kind
        case id
    }

    private enum Kind: String, Codable {
        case node, group
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        let id = try container.decode(UUID.self, forKey: .id)
        self = kind == .group ? .group(id) : .node(id)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .node(let id):
            try container.encode(Kind.node, forKey: .kind)
            try container.encode(id, forKey: .id)
        case .group(let id):
            try container.encode(Kind.group, forKey: .kind)
            try container.encode(id, forKey: .id)
        }
    }
}

struct GatewaySettings: Codable, Hashable {
    var proxyEnabled: Bool = false
    var proxyMode: ProxyModeChoice = .manual
    var primaryTarget: PrimaryTargetSelection?
    var activeRoutingProfileID: UUID = RoutingProfile.builtInBypassID
    var socksPort: Int = 1081
    var httpPort: Int = 8001
    var udpSupport: Bool = false
    var shareOverLan: Bool = false
    var useNativeXrayTun: Bool = false
    var restoreSystemProxyOnStop: Bool = false
    var selectedPacFileName: String = "pac.js"
    var dnsServers: [String] = ["localhost"]
    var logLevel: String = "warning"
    var observatoryProbeURL: String = "https://www.gstatic.com/generate_204"
    var observatoryProbeInterval: String = "30s"
    var themeMode: AppThemeMode = .system
}

struct AppStateV2: Codable {
    var schemaVersion: Int = 2
    var settings: GatewaySettings = GatewaySettings()
    var providers: [Provider] = []
    var routingGroups: [RoutingGroup] = []
    var routingProfiles: [RoutingProfile] = RoutingProfile.defaultBuiltIns()

    static func emptyDefault() -> AppStateV2 {
        let autoGroup = RoutingGroup(
            name: "Auto Best",
            slug: "auto-best",
            strategy: .leastPing,
            includeAllProviders: true
        )
        let localProvider = Provider(
            name: "Local Nodes",
            kind: .manual,
            nodes: []
        )
        var settings = GatewaySettings()
        settings.primaryTarget = .group(autoGroup.id)
        return AppStateV2(
            schemaVersion: 2,
            settings: settings,
            providers: [localProvider],
            routingGroups: [autoGroup],
            routingProfiles: RoutingProfile.defaultBuiltIns()
        )
    }

    mutating func mergeLatencies(_ results: [UUID: Int?], providerID: UUID?) -> Bool {
        var changed = false
        for p in providers.indices where providerID == nil || providerID == providers[p].id {
            for n in providers[p].nodes.indices {
                let id = providers[p].nodes[n].id
                if let value = results[id], value != providers[p].nodes[n].latencyMs {
                    providers[p].nodes[n].latencyMs = value
                    changed = true
                }
            }
        }
        return changed
    }

    func allNodes() -> [ProxyNode] {
        providers.filter { $0.isEnabled }.flatMap { $0.nodes }
    }

    func node(by id: UUID) -> ProxyNode? {
        for provider in providers {
            if let found = provider.nodes.first(where: { $0.id == id }) {
                return found
            }
        }
        return nil
    }

    func provider(containingNodeID id: UUID) -> Provider? {
        providers.first(where: { $0.nodes.contains(where: { $0.id == id }) })
    }

    func group(by id: UUID) -> RoutingGroup? {
        routingGroups.first(where: { $0.id == id })
    }

    func activeRoutingProfile() -> RoutingProfile {
        routingProfiles.first(where: { $0.id == settings.activeRoutingProfileID })
            ?? routingProfiles.first
            ?? RoutingProfile.defaultBuiltIns()[0]
    }

    func resolveMembers(for group: RoutingGroup) -> [ProxyNode] {
        let explicit = Set(group.explicitNodeIDs)
        let allowed = Set(group.providerIDs)
        let filter = group.nameFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let regex = filter.isEmpty ? nil : try? NSRegularExpression(pattern: filter, options: [.caseInsensitive])
        var seen = Set<UUID>()
        var members: [ProxyNode] = []
        for provider in providers {
            // Explicit IDs intentionally override the provider selection.
            if explicit.isEmpty && (!provider.isEnabled || (!group.includeAllProviders && !allowed.contains(provider.id))) {
                continue
            }
            for node in provider.nodes where !node.isFullConfigFile {
                if !explicit.isEmpty && !explicit.contains(node.id) { continue }
                if let regex {
                    let range = NSRange(location: 0, length: node.name.utf16.count)
                    guard regex.firstMatch(in: node.name, range: range) != nil else { continue }
                } else if !filter.isEmpty && !node.name.localizedCaseInsensitiveContains(filter) {
                    continue
                }
                if seen.insert(node.id).inserted { members.append(node) }
            }
        }
        return members
    }
}
