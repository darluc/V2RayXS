import Foundation

struct CompiledConfig {
    let configData: Data
    let prettyJSON: String
    let serverHosts: [String]
    let warnings: [String]
}

enum ConfigBuilder {
    static let directTag = "direct"
    static let blockTag = "decline"

    // MARK: - Build Complete Runtime Config

    static func compile(
        state: AppStateV2,
        logDirPath: String,
        allocatedTunName: String?,
        normalizeOutbound: (NSDictionary) -> NSDictionary
    ) -> CompiledConfig {
        var warnings: [String] = []

        // If primary target is a full raw config file, pass it straight through.
        if case .node(let nodeID) = state.settings.primaryTarget,
           let node = state.node(by: nodeID),
           case .fullConfigFile(let path) = node.payload {
            let fileURL = URL(fileURLWithPath: path)
            let rawData = (try? Data(contentsOf: fileURL)) ?? Data("{}".utf8)
            var hosts: [String] = []
            if let obj = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] {
                collectHosts(fromConfig: obj, into: &hosts)
            }
            let pretty = prettyJSONString(from: rawData)
            return CompiledConfig(configData: rawData, prettyJSON: pretty, serverHosts: hosts, warnings: warnings)
        }

        let settings = state.settings
        let profile = state.activeRoutingProfile()

        var nodeTagMap: [UUID: String] = [:]
        var usedTags: Set<String> = [directTag, blockTag, "main", "balance"]
        var outboundsByTag: [String: [String: Any]] = [:]
        var orderedOutboundTags: [String] = []
        var serverHosts: [String] = []

        var balancerDefsByGroupID: [UUID: [String: Any]] = [:]
        var usedBalancerTags: Set<String> = []
        var observatorySubjectTags: Set<String> = []

        func registerNode(_ node: ProxyNode) -> String? {
            if let existing = nodeTagMap[node.id] {
                return existing
            }
            guard !node.isFullConfigFile else { return nil }
            let tag = uniqueTag(from: node.name, id: node.id, usedTags: &usedTags)
            let rawDict = buildOutboundDictionary(for: node, tag: tag)
            let normalizedNS = normalizeOutbound(rawDict as NSDictionary)
            guard let normalized = normalizedNS as? [String: Any] else {
                warnings.append("Failed to normalize outbound '\(node.name)'.")
                return nil
            }
            nodeTagMap[node.id] = tag
            outboundsByTag[tag] = normalized
            orderedOutboundTags.append(tag)
            collectHosts(fromOutbound: normalized, into: &serverHosts)
            return tag
        }

        enum ResolvedRef {
            case outboundTag(String)
            case balancerTag(String)
        }

        // A group can be referenced by both the default route and many rules.
        // Reuse its exact tag instead of allocating a new one for every reference.
        var resolvedGroups: [UUID: ResolvedRef?] = [:]
        func resolveGroup(_ group: RoutingGroup) -> ResolvedRef? {
            if let existing = resolvedGroups[group.id] { return existing }
            let ref = buildGroup(group)
            resolvedGroups.updateValue(ref, forKey: group.id)
            return ref
        }

        func buildGroup(_ group: RoutingGroup) -> ResolvedRef? {
            let members = state.resolveMembers(for: group)
            guard !members.isEmpty else {
                warnings.append("Routing group '\(group.name)' matched 0 enabled nodes.")
                return nil
            }

            if group.strategy == .manualPin {
                let pinned = members.first(where: { $0.id == group.pinnedNodeID }) ?? members[0]
                guard let tag = registerNode(pinned) else { return nil }
                return .outboundTag(tag)
            }

            if members.count == 1 {
                guard let tag = registerNode(members[0]) else { return nil }
                return .outboundTag(tag)
            }

            let memberTags = members.compactMap { registerNode($0) }
            guard !memberTags.isEmpty else { return nil }
            if memberTags.count == 1 {
                return .outboundTag(memberTags[0])
            }

            let bTag = uniqueBalancerTag(for: group, usedTags: &usedBalancerTags)
            if balancerDefsByGroupID[group.id] == nil {
                var strategyObj: [String: Any] = [:]
                switch group.strategy {
                case .leastPing:
                    strategyObj["type"] = "leastPing"
                    observatorySubjectTags.formUnion(memberTags)
                case .roundRobin:
                    strategyObj["type"] = "roundRobin"
                case .random:
                    strategyObj["type"] = "random"
                case .manualPin:
                    strategyObj["type"] = "random"
                }

                var balancer: [String: Any] = [
                    "tag": bTag,
                    "selector": memberTags,
                    "strategy": strategyObj
                ]

                if let fbID = group.fallbackNodeID,
                   let fbNode = state.node(by: fbID),
                   let fbTag = registerNode(fbNode) {
                    balancer["fallbackTag"] = fbTag
                } else if group.strategy == .leastPing, let firstTag = memberTags.first {
                    balancer["fallbackTag"] = firstTag
                }

                balancerDefsByGroupID[group.id] = balancer
            }
            return .balancerTag(bTag)
        }

        func resolvePrimaryTarget() -> ResolvedRef {
            if let primary = settings.primaryTarget {
                switch primary {
                case .node(let id):
                    if let node = state.node(by: id), let tag = registerNode(node) {
                        return .outboundTag(tag)
                    }
                case .group(let id):
                    if let group = state.group(by: id), let ref = resolveGroup(group) {
                        return ref
                    }
                }
            }
            // Fallback to first usable node
            if let first = state.allNodes().first(where: { !$0.isFullConfigFile }),
               let tag = registerNode(first) {
                return .outboundTag(tag)
            }
            warnings.append("No active node selected; defaulting outbound traffic to direct.")
            return .outboundTag(directTag)
        }

        func resolveTarget(_ target: RoutingTarget) -> ResolvedRef {
            switch target {
            case .main:
                return resolvePrimaryTarget()
            case .direct:
                return .outboundTag(directTag)
            case .block:
                return .outboundTag(blockTag)
            case .group(let id):
                if let group = state.group(by: id), let ref = resolveGroup(group) {
                    return ref
                }
                return resolvePrimaryTarget()
            case .node(let id):
                if let node = state.node(by: id), let tag = registerNode(node) {
                    return .outboundTag(tag)
                }
                return resolvePrimaryTarget()
            }
        }

        // Compile routing rules
        var xrayRules: [[String: Any]] = []
        for rule in profile.rules where rule.isEnabled {
            var r: [String: Any] = ["type": "field"]
            var hasMatcher = false

            let domains = rule.domains.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !domains.isEmpty { r["domain"] = domains; hasMatcher = true }

            let ips = rule.ips.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !ips.isEmpty { r["ip"] = ips; hasMatcher = true }

            let procs = normalizeProcessMatchers(rule.processes)
            if !procs.isEmpty { r["process"] = procs; hasMatcher = true }

            let port = rule.port.trimmingCharacters(in: .whitespacesAndNewlines)
            if !port.isEmpty { r["port"] = port; hasMatcher = true }

            let net = rule.network.trimmingCharacters(in: .whitespacesAndNewlines)
            if !net.isEmpty { r["network"] = net; hasMatcher = true }

            let inbounds = rule.inboundTags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !inbounds.isEmpty { r["inboundTag"] = inbounds; hasMatcher = true }

            let protos = rule.protocols.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !protos.isEmpty { r["protocol"] = protos; hasMatcher = true }

            guard hasMatcher else { continue }

            switch resolveTarget(rule.target) {
            case .outboundTag(let tag):
                r["outboundTag"] = tag
            case .balancerTag(let bTag):
                r["balancerTag"] = bTag
            }
            xrayRules.append(r)
        }

        // Catch-all final rule
        var finalRule: [String: Any] = ["type": "field", "port": "0-65535"]
        switch resolveTarget(profile.finalTarget) {
        case .outboundTag(let tag):
            finalRule["outboundTag"] = tag
        case .balancerTag(let bTag):
            finalRule["balancerTag"] = bTag
        }
        xrayRules.append(finalRule)

        // Ensure direct & block outbounds exist
        let directOutbound: [String: Any] = ["protocol": "freedom", "tag": directTag, "settings": [:]]
        let blockOutbound: [String: Any] = ["protocol": "blackhole", "tag": blockTag, "settings": [:]]

        var outboundsArray: [[String: Any]] = orderedOutboundTags.compactMap { outboundsByTag[$0] }
        outboundsArray.append(directOutbound)
        outboundsArray.append(blockOutbound)

        // Inbounds
        let listenAddress = settings.shareOverLan ? "0.0.0.0" : "127.0.0.1"
        var inbounds: [[String: Any]] = [
            [
                "tag": "socksinbound",
                "listen": listenAddress,
                "port": settings.socksPort,
                "protocol": "socks",
                "settings": [
                    "auth": "noauth",
                    "ip": listenAddress,
                    "udp": settings.udpSupport
                ]
            ],
            [
                "tag": "httpinbound",
                "listen": listenAddress,
                "port": settings.httpPort,
                "protocol": "http",
                "settings": [
                    "timeout": 0
                ]
            ]
        ]

        if settings.proxyMode == .tun, settings.useNativeXrayTun, let tunName = allocatedTunName, !tunName.isEmpty {
            inbounds.append([
                "tag": "tuninbound",
                "port": 0,
                "protocol": "tun",
                "settings": [
                    "name": tunName,
                    "MTU": 1500
                ]
            ])
        }

        // DNS
        let dnsServers = settings.dnsServers
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // Routing object
        var routing: [String: Any] = [
            "domainStrategy": profile.domainStrategy,
            "rules": xrayRules
        ]
        if !balancerDefsByGroupID.isEmpty {
            routing["balancers"] = Array(balancerDefsByGroupID.values)
                .sorted { ($0["tag"] as? String ?? "") < ($1["tag"] as? String ?? "") }
        }

        var root: [String: Any] = [
            "log": [
                "access": "\(logDirPath)/access.log",
                "error": "\(logDirPath)/error.log",
                "loglevel": settings.logLevel
            ],
            "inbounds": inbounds,
            "dns": [
                "servers": dnsServers.isEmpty ? ["localhost"] : dnsServers
            ],
            "outbounds": outboundsArray,
            "routing": routing
        ]

        if !observatorySubjectTags.isEmpty {
            root["observatory"] = [
                "subjectSelector": Array(observatorySubjectTags).sorted(),
                "probeURL": settings.observatoryProbeURL.isEmpty ? "https://www.gstatic.com/generate_204" : settings.observatoryProbeURL,
                "probeInterval": settings.observatoryProbeInterval.isEmpty ? "30s" : settings.observatoryProbeInterval,
                "enableConcurrency": true
            ]
        }

        let compactData = (try? JSONSerialization.data(withJSONObject: root, options: [])) ?? Data("{}".utf8)
        let prettyData = (try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])) ?? compactData
        let prettyString = String(data: prettyData, encoding: .utf8) ?? "{}"

        return CompiledConfig(
            configData: compactData,
            prettyJSON: prettyString,
            serverHosts: serverHosts,
            warnings: warnings
        )
    }

    // MARK: - Process Rule Normalization

    static func normalizeProcessMatchers(_ rawList: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        func appendUnique(_ value: String) {
            if seen.insert(value).inserted {
                result.append(value)
            }
        }

        for raw in rawList {
            var entry = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entry.isEmpty else { continue }

            if entry == "self/" || entry == "xray/" {
                appendUnique(entry)
                continue
            }

            // macOS .app bundles contain helper/network subprocesses inside the bundle;
            // trailing "/" puts the entry into Xray's Folders prefix matcher so all helpers match.
            if entry.lowercased().hasSuffix(".app") {
                entry.append("/")
            }

            appendUnique(entry)

            if entry.hasPrefix("/") {
                let hadSlash = entry.hasSuffix("/")
                let trimmedPath = hadSlash ? String(entry.dropLast()) : entry
                let resolved = URL(fileURLWithPath: trimmedPath).resolvingSymlinksInPath().path
                if !resolved.isEmpty && resolved != trimmedPath {
                    appendUnique(hadSlash && !resolved.hasSuffix("/") ? resolved + "/" : resolved)
                }
            }
        }

        return result
    }

    // MARK: - Flat Xray v26.12.22 Outbound Dictionary Builder

    static func buildOutboundDictionary(for node: ProxyNode, tag: String) -> [String: Any] {
        switch node.payload {
        case .rawOutboundJSON(let json):
            if let data = json.data(using: .utf8),
               var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                dict["tag"] = tag
                return dict
            }
            return ["tag": tag, "protocol": "freedom", "settings": [:]]

        case .fullConfigFile:
            return ["tag": tag, "protocol": "freedom", "settings": [:]]

        case .structured(let cfg):
            var settings: [String: Any] = [
                "address": cfg.address.trimmingCharacters(in: .whitespacesAndNewlines),
                "port": cfg.port,
                "level": cfg.level
            ]

            switch cfg.proto {
            case .vless:
                settings["id"] = cfg.userID.trimmingCharacters(in: .whitespacesAndNewlines)
                let enc = cfg.vlessEncryption.trimmingCharacters(in: .whitespacesAndNewlines)
                settings["encryption"] = enc.isEmpty ? "none" : enc
                let flow = cfg.vlessFlow.trimmingCharacters(in: .whitespacesAndNewlines)
                if !flow.isEmpty {
                    settings["flow"] = flow
                }
            case .vmess:
                settings["id"] = cfg.userID.trimmingCharacters(in: .whitespacesAndNewlines)
                settings["security"] = cfg.vmessSecurity.isEmpty ? "auto" : cfg.vmessSecurity
            case .trojan:
                settings["password"] = cfg.password
            case .shadowsocks:
                settings["method"] = cfg.ssMethod.isEmpty ? "aes-256-gcm" : cfg.ssMethod
                settings["password"] = cfg.password
            case .socks, .http:
                if !cfg.proxyUsername.isEmpty {
                    settings["user"] = cfg.proxyUsername
                }
                if !cfg.password.isEmpty {
                    settings["pass"] = cfg.password
                }
            }

            let streamSettings = buildStreamSettings(from: cfg)
            var outbound: [String: Any] = [
                "tag": tag,
                "sendThrough": cfg.sendThrough.isEmpty ? "0.0.0.0" : cfg.sendThrough,
                "protocol": cfg.proto.rawValue,
                "settings": settings,
                "streamSettings": streamSettings
            ]

            if cfg.muxEnabled {
                outbound["mux"] = [
                    "enabled": true,
                    "concurrency": max(1, cfg.muxConcurrency)
                ]
            }
            return outbound
        }
    }

    private static func buildStreamSettings(from cfg: StructuredNodeConfig) -> [String: Any] {
        var stream: [String: Any] = [
            "network": cfg.network.rawValue,
            "security": cfg.security.rawValue
        ]

        switch cfg.network {
        case .tcp:
            if cfg.tcpHeaderType == "http",
               let data = cfg.tcpHeaderJSON.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                stream["tcpSettings"] = ["header": obj]
            } else {
                stream["tcpSettings"] = ["header": ["type": "none"]]
            }
        case .ws:
            var ws: [String: Any] = ["path": cfg.wsPath]
            var headers = cfg.wsHeaders
            let host = cfg.wsHost.trimmingCharacters(in: .whitespacesAndNewlines)
            if !host.isEmpty {
                ws["host"] = host
                headers["Host"] = host
            }
            if !headers.isEmpty {
                ws["headers"] = headers
            }
            stream["wsSettings"] = ws
        case .xhttp:
            var xhttp: [String: Any] = [
                "path": cfg.xhttpPath.isEmpty ? "/" : cfg.xhttpPath,
                "mode": cfg.xhttpMode.isEmpty ? "auto" : cfg.xhttpMode
            ]
            if !cfg.xhttpHost.isEmpty {
                xhttp["host"] = cfg.xhttpHost
            }
            let extra = cfg.xhttpExtraJSON.trimmingCharacters(in: .whitespacesAndNewlines)
            if !extra.isEmpty,
               let data = extra.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                xhttp["extra"] = obj
            }
            stream["xhttpSettings"] = xhttp
        case .httpupgrade:
            var up: [String: Any] = ["path": cfg.httpUpgradePath.isEmpty ? "/" : cfg.httpUpgradePath]
            if !cfg.httpUpgradeHost.isEmpty {
                up["host"] = cfg.httpUpgradeHost
            }
            stream["httpupgradeSettings"] = up
        case .grpc:
            var grpc: [String: Any] = [
                "serviceName": cfg.grpcServiceName,
                "multiMode": cfg.grpcMultiMode
            ]
            if !cfg.grpcAuthority.isEmpty {
                grpc["authority"] = cfg.grpcAuthority
            }
            stream["grpcSettings"] = grpc
        case .kcp:
            stream["kcpSettings"] = [
                "mtu": cfg.kcpMTU,
                "tti": cfg.kcpTTI,
                "uplinkCapacity": cfg.kcpUplinkCapacity,
                "downlinkCapacity": cfg.kcpDownlinkCapacity,
                "congestion": cfg.kcpCongestion,
                "readBufferSize": cfg.kcpReadBufferSize,
                "writeBufferSize": cfg.kcpWriteBufferSize
            ]
        case .http, .quic:
            break
        }

        switch cfg.security {
        case .tls:
            var tls: [String: Any] = [:]
            if !cfg.serverName.isEmpty { tls["serverName"] = cfg.serverName }
            if !cfg.fingerprint.isEmpty { tls["fingerprint"] = cfg.fingerprint }
            let alpn = cfg.alpn
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !alpn.isEmpty { tls["alpn"] = alpn }
            if cfg.allowInsecure { tls["allowInsecure"] = true }
            if cfg.allowInsecureCiphers { tls["allowInsecureCiphers"] = true }
            if !cfg.pinnedPeerCertSha256.isEmpty { tls["pinnedPeerCertSha256"] = cfg.pinnedPeerCertSha256 }
            if !cfg.verifyPeerCertByName.isEmpty { tls["verifyPeerCertByName"] = cfg.verifyPeerCertByName }
            if !cfg.echConfigList.isEmpty { tls["echConfigList"] = cfg.echConfigList }
            stream["tlsSettings"] = tls
        case .reality:
            var reality: [String: Any] = ["show": false]
            if !cfg.serverName.isEmpty { reality["serverName"] = cfg.serverName }
            reality["fingerprint"] = cfg.fingerprint.isEmpty ? "chrome" : cfg.fingerprint
            if !cfg.realityPublicKey.isEmpty {
                reality["publicKey"] = cfg.realityPublicKey
                reality["password"] = cfg.realityPublicKey
            }
            if !cfg.realityShortId.isEmpty { reality["shortId"] = cfg.realityShortId }
            if !cfg.realitySpiderX.isEmpty { reality["spiderX"] = cfg.realitySpiderX }
            if !cfg.realityMLDSA65Verify.isEmpty { reality["mldsa65Verify"] = cfg.realityMLDSA65Verify }
            stream["realitySettings"] = reality
        case .none:
            break
        }

        if cfg.tcpFastOpen {
            stream["sockopt"] = ["tcpFastOpen": true]
        }

        let fm = cfg.finalmaskJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fm.isEmpty,
           let data = fm.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            stream["finalmask"] = obj
        }

        return stream
    }

    // MARK: - Utilities

    private static func uniqueTag(from name: String, id: UUID, usedTags: inout Set<String>) -> String {
        let base = sanitizeTag(name)
        var candidate = base
        if usedTags.contains(candidate) {
            let suffix = id.uuidString.prefix(6).lowercased()
            candidate = "\(base)-\(suffix)"
        }
        var counter = 2
        while usedTags.contains(candidate) {
            candidate = "\(base)-\(counter)"
            counter += 1
        }
        usedTags.insert(candidate)
        return candidate
    }

    private static func uniqueBalancerTag(for group: RoutingGroup, usedTags: inout Set<String>) -> String {
        let base = "group-\(sanitizeTag(group.slug.isEmpty ? group.name : group.slug))"
        var candidate = base
        var counter = 2
        while usedTags.contains(candidate) {
            candidate = "\(base)-\(counter)"
            counter += 1
        }
        usedTags.insert(candidate)
        return candidate
    }

    private static func sanitizeTag(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.map { ch -> Character in
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_") { return ch }
            return "-"
        }
        let collapsed = String(cleaned)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return collapsed.isEmpty ? "node" : String(collapsed.prefix(36))
    }

    private static func collectHosts(fromConfig obj: [String: Any], into hosts: inout [String]) {
        if let single = obj["outbound"] as? [String: Any] {
            collectHosts(fromOutbound: single, into: &hosts)
        }
        if let list = obj["outbounds"] as? [[String: Any]] {
            for item in list {
                collectHosts(fromOutbound: item, into: &hosts)
            }
        }
        if let detour = obj["outboundDetour"] as? [[String: Any]] {
            for item in detour {
                collectHosts(fromOutbound: item, into: &hosts)
            }
        }
    }

    private static func collectHosts(fromOutbound outbound: [String: Any], into hosts: inout [String]) {
        guard let settings = outbound["settings"] as? [String: Any] else { return }
        if let addr = (settings["address"] as? String) ?? (settings["server"] as? String),
           !addr.isEmpty, !hosts.contains(addr) {
            hosts.append(addr)
        }
        if let vnext = settings["vnext"] as? [[String: Any]] {
            for item in vnext {
                if let addr = item["address"] as? String, !addr.isEmpty, !hosts.contains(addr) {
                    hosts.append(addr)
                }
            }
        }
        if let servers = settings["servers"] as? [[String: Any]] {
            for item in servers {
                if let addr = (item["address"] as? String) ?? (item["server"] as? String),
                   !addr.isEmpty, !hosts.contains(addr) {
                    hosts.append(addr)
                }
            }
        }
    }

    private static func prettyJSONString(from data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: pretty, encoding: .utf8) {
            return text
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
