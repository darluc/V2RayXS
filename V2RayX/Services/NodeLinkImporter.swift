import Foundation

enum NodeLinkImporter {
    // MARK: - Public Entry Points

    static func parseAnyInput(_ rawText: String) -> (nodes: [ProxyNode], rules: [RoutingProfile], warnings: [String]) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], [], []) }

        // 1. Try JSON payload directly
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            if let data = trimmed.data(using: .utf8) {
                let jsonResult = parseJSONData(data, fallbackName: "Imported Node")
                if !jsonResult.nodes.isEmpty || !jsonResult.rules.isEmpty {
                    return jsonResult
                }
            }
        }

        // 2. Try base64 decoding for multi-line subscription text
        var expandedText = trimmed
        if !trimmed.contains("://"), let decoded = decodeBase64Flexible(trimmed), decoded.contains("://") {
            expandedText = decoded
        }

        var nodes: [ProxyNode] = []
        var warnings: [String] = []
        let lines = expandedText
            .replacingOccurrences(of: "\r", with: "")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for line in lines {
            if let node = parseShareLink(line, warnings: &warnings) {
                nodes.append(node)
            } else if line.hasPrefix("{") || line.hasPrefix("[") {
                if let data = line.data(using: .utf8) {
                    let res = parseJSONData(data, fallbackName: "Imported Node")
                    nodes.append(contentsOf: res.nodes)
                    warnings.append(contentsOf: res.warnings)
                }
            }
        }
        return (nodes, [], warnings)
    }

    static func parseShareLink(_ link: String, warnings: inout [String]) -> ProxyNode? {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        if lower.hasPrefix("vless://") {
            return parseStandardXrayLink(trimmed, warnings: &warnings)
        }
        if lower.hasPrefix("vmess://") {
            if let node = parseStandardXrayLink(trimmed, warnings: &warnings) {
                return node
            }
            return parseLegacyVMessV2RayN(trimmed)
        }
        if lower.hasPrefix("trojan://") {
            return parseTrojanLink(trimmed)
        }
        if lower.hasPrefix("ss://") {
            return parseShadowsocksLink(trimmed)
        }
        return nil
    }

    static func parseJSONData(_ data: Data, fallbackName: String) -> (nodes: [ProxyNode], rules: [RoutingProfile], warnings: [String]) {
        var nodes: [ProxyNode] = []
        var profiles: [RoutingProfile] = []
        var warnings: [String] = []

        guard let jsonObject = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return ([], [], ["Invalid JSON content."])
        }

        if let array = jsonObject as? [[String: Any]] {
            for item in array {
                if let node = nodeFromOutboundDict(item, fallbackName: fallbackName) {
                    nodes.append(node)
                }
            }
            return (nodes, profiles, warnings)
        }

        guard let dict = jsonObject as? [String: Any] else {
            return ([], [], ["Unsupported JSON root value."])
        }

        // Single outbound object
        if dict["protocol"] is String {
            if let node = nodeFromOutboundDict(dict, fallbackName: fallbackName) {
                nodes.append(node)
            }
            return (nodes, profiles, warnings)
        }

        // Full Xray/V2Ray config file
        var outbounds: [[String: Any]] = []
        if let single = dict["outbound"] as? [String: Any] {
            outbounds.append(single)
        }
        if let detour = dict["outboundDetour"] as? [[String: Any]] {
            outbounds.append(contentsOf: detour)
        }
        if let list = dict["outbounds"] as? [[String: Any]] {
            outbounds.append(contentsOf: list)
        }

        for outbound in outbounds {
            let proto = (outbound["protocol"] as? String ?? "").lowercased()
            if proto == "freedom" || proto == "blackhole" || proto == "dns" {
                continue
            }
            if let node = nodeFromOutboundDict(outbound, fallbackName: fallbackName) {
                nodes.append(node)
            }
        }

        // Routing blocks
        if let routing = dict["routing"] as? [String: Any],
           let profile = routingProfileFromDict(routing, fallbackName: fallbackName) {
            profiles.append(profile)
        }
        if let routings = dict["routings"] as? [[String: Any]] {
            for routing in routings {
                if let profile = routingProfileFromDict(routing, fallbackName: fallbackName) {
                    profiles.append(profile)
                }
            }
        }

        // Standalone Shadowsocks JSON config
        if let server = dict["server"] as? String,
           let port = intValue(dict["server_port"]),
           let password = dict["password"] as? String,
           let method = dict["method"] as? String {
            var cfg = StructuredNodeConfig()
            cfg.proto = .shadowsocks
            cfg.address = server
            cfg.port = port
            cfg.password = password
            cfg.ssMethod = method
            cfg.tcpFastOpen = (dict["fast_open"] as? Bool) ?? false
            let name = (dict["tag"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            nodes.append(ProxyNode(name: (name?.isEmpty == false ? name! : "\(server):\(port)"), payload: .structured(cfg)))
        }

        if nodes.isEmpty && profiles.isEmpty {
            warnings.append("No supported outbounds or routing rules found in JSON.")
        }
        return (nodes, profiles, warnings)
    }

    // MARK: - Outbound Dictionary <-> StructuredNodeConfig

    static func nodeFromOutboundDict(_ outbound: [String: Any], fallbackName: String) -> ProxyNode? {
        let tag = (outbound["tag"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let protoStr = (outbound["protocol"] as? String ?? "").lowercased()
        let name = (tag?.isEmpty == false ? tag! : fallbackName)

        if outbound["x-ignore-node"] == nil,
           (protoStr == "vmess" || protoStr == "vless"),
           let profiles = ServerProfile.profiles(fromJson: outbound) as? [ServerProfile],
           let first = profiles.first {
            let cfg = structuredConfig(from: first)
            return ProxyNode(name: name, payload: .structured(cfg))
        }

        // Parse simple flat or legacy trojan/shadowsocks/socks/http into StructuredNodeConfig when possible
        if outbound["x-ignore-node"] == nil,
           let proto = OutboundProtocolKind(rawValue: protoStr),
           proto != .vmess && proto != .vless,
           let normalized = normalizedOutboundForXrayCore(outbound, true, nil) as? [String: Any],
           let settings = normalized["settings"] as? [String: Any],
           let address = settings["address"] as? String, !address.isEmpty,
           let port = intValue(settings["port"]), port > 0 {
            var cfg = StructuredNodeConfig()
            cfg.proto = proto
            cfg.address = address
            cfg.port = port
            cfg.level = intValue(settings["level"]) ?? 0
            cfg.sendThrough = (normalized["sendThrough"] as? String) ?? "0.0.0.0"

            switch proto {
            case .trojan:
                cfg.password = (settings["password"] as? String) ?? ""
            case .shadowsocks:
                cfg.password = (settings["password"] as? String) ?? ""
                cfg.ssMethod = (settings["method"] as? String) ?? "aes-256-gcm"
            case .socks, .http:
                cfg.proxyUsername = (settings["user"] as? String) ?? ""
                cfg.password = (settings["pass"] as? String) ?? ""
            default:
                break
            }

            if let stream = normalized["streamSettings"] as? [String: Any] {
                applyStreamSettings(stream, to: &cfg)
            }
            if let mux = normalized["mux"] as? [String: Any] {
                cfg.muxEnabled = (mux["enabled"] as? Bool) ?? false
                cfg.muxConcurrency = intValue(mux["concurrency"]) ?? 8
            }
            return ProxyNode(name: name, payload: .structured(cfg))
        }

        // Preserve any exotic or custom outbound as raw JSON
        if let data = try? JSONSerialization.data(withJSONObject: outbound, options: [.prettyPrinted, .sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            return ProxyNode(name: name, payload: .rawOutboundJSON(json))
        }
        return nil
    }

    static func structuredConfig(from profile: ServerProfile) -> StructuredNodeConfig {
        var cfg = StructuredNodeConfig()
        cfg.proto = (profile.protocol == vless) ? .vless : .vmess
        cfg.address = profile.address ?? ""
        cfg.port = Int(profile.port)
        cfg.userID = profile.userId ?? ""
        cfg.vlessEncryption = profile.userEncryption ?? "none"
        cfg.level = Int(profile.level)
        cfg.sendThrough = profile.sendThrough ?? "0.0.0.0"

        let flowList = ["", "xtls-rprx-direct", "xtls-rprx-direct-udp443", "xtls-rprx-origin", "xtls-rprx-origin-udp443", "xtls-rprx-splice", "xtls-rprx-splice-udp443", "xtls-rprx-vision", "xtls-rprx-vision-udp443"]
        let flowIdx = Int(profile.flow.rawValue)
        cfg.vlessFlow = flowIdx >= 0 && flowIdx < flowList.count ? flowList[flowIdx] : ""

        let secList = ["none", "auto", "aes-128-gcm", "chacha20-poly1305"]
        let secIdx = Int(profile.security.rawValue)
        cfg.vmessSecurity = secIdx >= 0 && secIdx < secList.count ? secList[secIdx] : "auto"

        let netList: [TransportKind] = [.tcp, .kcp, .ws, .http, .quic, .grpc, .httpupgrade, .xhttp]
        let netIdx = Int(profile.network.rawValue)
        cfg.network = netIdx >= 0 && netIdx < netList.count ? netList[netIdx] : .tcp

        if let stream = profile.streamSettings as? [String: Any] {
            applyStreamSettings(stream, to: &cfg)
        }
        if let mux = profile.muxSettings as? [String: Any] {
            cfg.muxEnabled = (mux["enabled"] as? Bool) ?? false
            cfg.muxConcurrency = intValue(mux["concurrency"]) ?? 8
        }
        return cfg
    }

    private static func applyStreamSettings(_ stream: [String: Any], to cfg: inout StructuredNodeConfig) {
        if let netStr = stream["network"] as? String {
            switch netStr.lowercased() {
            case "raw", "tcp": cfg.network = .tcp
            case "mkcp", "kcp": cfg.network = .kcp
            case "websocket", "ws": cfg.network = .ws
            case "splithttp", "xhttp": cfg.network = .xhttp
            case "grpc": cfg.network = .grpc
            case "httpupgrade": cfg.network = .httpupgrade
            case "http", "h2", "h3": cfg.network = .http
            case "quic": cfg.network = .quic
            default: break
            }
        }

        if let tcp = stream["tcpSettings"] as? [String: Any],
           let header = tcp["header"] as? [String: Any] {
            cfg.tcpHeaderType = (header["type"] as? String) ?? "none"
            if let data = try? JSONSerialization.data(withJSONObject: header, options: [.prettyPrinted]),
               let text = String(data: data, encoding: .utf8) {
                cfg.tcpHeaderJSON = text
            }
        }

        if let ws = stream["wsSettings"] as? [String: Any] {
            cfg.wsPath = (ws["path"] as? String) ?? "/"
            cfg.wsHost = (ws["host"] as? String) ?? ""
            if let headers = ws["headers"] as? [String: String] {
                cfg.wsHeaders = headers
                if cfg.wsHost.isEmpty, let h = headers["Host"] {
                    cfg.wsHost = h
                }
            }
        }

        if let xhttp = stream["xhttpSettings"] as? [String: Any] {
            cfg.xhttpPath = (xhttp["path"] as? String) ?? "/"
            cfg.xhttpHost = (xhttp["host"] as? String) ?? ""
            cfg.xhttpMode = (xhttp["mode"] as? String) ?? "auto"
            if let extra = xhttp["extra"],
               let data = try? JSONSerialization.data(withJSONObject: extra, options: [.prettyPrinted]),
               let text = String(data: data, encoding: .utf8) {
                cfg.xhttpExtraJSON = text
            }
        }

        if let upgrade = stream["httpupgradeSettings"] as? [String: Any] {
            cfg.httpUpgradePath = (upgrade["path"] as? String) ?? "/"
            cfg.httpUpgradeHost = (upgrade["host"] as? String) ?? ""
        }

        if let grpc = stream["grpcSettings"] as? [String: Any] {
            cfg.grpcServiceName = (grpc["serviceName"] as? String) ?? ""
            cfg.grpcAuthority = (grpc["authority"] as? String) ?? ""
            cfg.grpcMultiMode = (grpc["multiMode"] as? Bool) ?? false
        }

        if let kcp = stream["kcpSettings"] as? [String: Any] {
            cfg.kcpMTU = intValue(kcp["mtu"]) ?? 1350
            cfg.kcpTTI = intValue(kcp["tti"]) ?? 20
            cfg.kcpUplinkCapacity = intValue(kcp["uplinkCapacity"]) ?? 5
            cfg.kcpDownlinkCapacity = intValue(kcp["downlinkCapacity"]) ?? 20
            cfg.kcpCongestion = (kcp["congestion"] as? Bool) ?? false
            cfg.kcpReadBufferSize = intValue(kcp["readBufferSize"]) ?? 1
            cfg.kcpWriteBufferSize = intValue(kcp["writeBufferSize"]) ?? 1
        }

        if let sockopt = stream["sockopt"] as? [String: Any] {
            cfg.tcpFastOpen = (sockopt["tcpFastOpen"] as? Bool) ?? false
        }

        if let finalmask = stream["finalmask"],
           let data = try? JSONSerialization.data(withJSONObject: finalmask, options: [.prettyPrinted]),
           let text = String(data: data, encoding: .utf8) {
            cfg.finalmaskJSON = text
        }

        let secStr = (stream["security"] as? String ?? "none").lowercased()
        switch secStr {
        case "tls":
            cfg.security = .tls
            if let tls = stream["tlsSettings"] as? [String: Any] {
                applyTLSSettings(tls, to: &cfg)
            }
        case "xtls":
            // Legacy XTLS migrates cleanly to TLS for editing/UI display
            cfg.security = .tls
            if let xtls = stream["xtlsSettings"] as? [String: Any] {
                applyTLSSettings(xtls, to: &cfg)
            }
        case "reality":
            cfg.security = .reality
            if let reality = stream["realitySettings"] as? [String: Any] {
                cfg.serverName = (reality["serverName"] as? String) ?? ""
                cfg.fingerprint = (reality["fingerprint"] as? String) ?? "chrome"
                cfg.realityPublicKey = (reality["publicKey"] as? String) ?? (reality["password"] as? String) ?? ""
                cfg.realityShortId = (reality["shortId"] as? String) ?? ""
                cfg.realitySpiderX = (reality["spiderX"] as? String) ?? ""
                cfg.realityMLDSA65Verify = (reality["mldsa65Verify"] as? String) ?? ""
            }
        default:
            cfg.security = .none
        }
    }

    private static func applyTLSSettings(_ tls: [String: Any], to cfg: inout StructuredNodeConfig) {
        cfg.serverName = (tls["serverName"] as? String) ?? ""
        cfg.fingerprint = (tls["fingerprint"] as? String) ?? "chrome"
        if let alpnArray = tls["alpn"] as? [String] {
            cfg.alpn = alpnArray.joined(separator: ",")
        } else if let alpnStr = tls["alpn"] as? String {
            cfg.alpn = alpnStr
        }
        cfg.allowInsecure = (tls["allowInsecure"] as? Bool) ?? false
        cfg.allowInsecureCiphers = (tls["allowInsecureCiphers"] as? Bool) ?? false
        cfg.pinnedPeerCertSha256 = (tls["pinnedPeerCertSha256"] as? String) ?? ""
        cfg.verifyPeerCertByName = (tls["verifyPeerCertByName"] as? String) ?? ""
        cfg.echConfigList = (tls["echConfigList"] as? String) ?? ""
    }

    // MARK: - Protocol Link Parsers

    private static func parseStandardXrayLink(_ link: String, warnings: inout [String]) -> ProxyNode? {
        guard let result = try? XrayShareLinkParser.parseLink(link) else {
            return nil
        }
        warnings.append(contentsOf: result.warnings)
        let cfg = structuredConfig(from: result.profile)
        let name = (result.profile.outboundTag?.isEmpty == false ? result.profile.outboundTag! : "\(cfg.address):\(cfg.port)")
        return ProxyNode(name: name, payload: .structured(cfg))
    }

    private static func parseLegacyVMessV2RayN(_ link: String) -> ProxyNode? {
        guard link.lowercased().hasPrefix("vmess://") else { return nil }
        let encoded = String(link.dropFirst(8))
        guard let decoded = decodeBase64Flexible(encoded),
              let data = decoded.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var cfg = StructuredNodeConfig()
        cfg.proto = .vmess
        cfg.address = (obj["add"] as? String) ?? ""
        cfg.port = intValue(obj["port"]) ?? 0
        cfg.userID = (obj["id"] as? String) ?? ""
        cfg.vmessSecurity = (obj["scy"] as? String) ?? "auto"
        guard !cfg.address.isEmpty, cfg.port > 0, !cfg.userID.isEmpty else { return nil }

        let net = (obj["net"] as? String ?? "tcp").lowercased()
        switch net {
        case "ws", "websocket":
            cfg.network = .ws
            cfg.wsPath = (obj["path"] as? String) ?? "/"
            cfg.wsHost = (obj["host"] as? String) ?? ""
            if !cfg.wsHost.isEmpty { cfg.wsHeaders["Host"] = cfg.wsHost }
        case "grpc":
            cfg.network = .grpc
            cfg.grpcServiceName = (obj["path"] as? String) ?? ""
            cfg.grpcMultiMode = ((obj["type"] as? String) ?? "") == "multi"
        case "httpupgrade":
            cfg.network = .httpupgrade
            cfg.httpUpgradePath = (obj["path"] as? String) ?? "/"
            cfg.httpUpgradeHost = (obj["host"] as? String) ?? ""
        case "xhttp", "splithttp":
            cfg.network = .xhttp
            cfg.xhttpPath = (obj["path"] as? String) ?? "/"
            cfg.xhttpHost = (obj["host"] as? String) ?? ""
            cfg.xhttpMode = (obj["mode"] as? String) ?? "auto"
        case "kcp", "mkcp":
            cfg.network = .kcp
        default:
            cfg.network = .tcp
            if let type = obj["type"] as? String, type == "http" {
                cfg.tcpHeaderType = "http"
            }
        }

        if let tls = obj["tls"] as? String, tls.lowercased() == "tls" {
            cfg.security = .tls
            cfg.serverName = (obj["sni"] as? String)?.isEmpty == false ? (obj["sni"] as! String) : cfg.address
            cfg.fingerprint = (obj["fp"] as? String)?.isEmpty == false ? (obj["fp"] as! String) : "chrome"
            if let alpn = obj["alpn"] as? String, !alpn.isEmpty {
                cfg.alpn = alpn
            }
        }

        let remark = (obj["ps"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (remark?.isEmpty == false ? remark! : "\(cfg.address):\(cfg.port)")
        return ProxyNode(name: name, payload: .structured(cfg))
    }

    private static func parseTrojanLink(_ link: String) -> ProxyNode? {
        guard let components = URLComponents(string: link),
              let host = components.host, !host.isEmpty,
              let port = components.port, port > 0, port <= 65535 else {
            return nil
        }
        let password = components.user ?? ""
        guard !password.isEmpty else { return nil }

        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }

        var cfg = StructuredNodeConfig()
        cfg.proto = .trojan
        cfg.address = host
        cfg.port = port
        cfg.password = password

        let type = (query["type"] ?? "tcp").lowercased()
        switch type {
        case "ws", "websocket":
            cfg.network = .ws
            cfg.wsPath = query["path"] ?? "/"
            cfg.wsHost = query["host"] ?? ""
            if !cfg.wsHost.isEmpty { cfg.wsHeaders["Host"] = cfg.wsHost }
        case "grpc":
            cfg.network = .grpc
            cfg.grpcServiceName = query["serviceName"] ?? ""
            cfg.grpcAuthority = query["authority"] ?? ""
            cfg.grpcMultiMode = (query["mode"] ?? "") == "multi"
        case "httpupgrade":
            cfg.network = .httpupgrade
            cfg.httpUpgradePath = query["path"] ?? "/"
            cfg.httpUpgradeHost = query["host"] ?? ""
        case "xhttp", "splithttp":
            cfg.network = .xhttp
            cfg.xhttpPath = query["path"] ?? "/"
            cfg.xhttpHost = query["host"] ?? ""
            cfg.xhttpMode = query["mode"] ?? "auto"
        default:
            cfg.network = .tcp
        }

        let sec = (query["security"] ?? "tls").lowercased()
        if sec == "reality" {
            cfg.security = .reality
            cfg.serverName = query["sni"] ?? host
            cfg.fingerprint = query["fp"] ?? "chrome"
            cfg.realityPublicKey = query["pbk"] ?? ""
            cfg.realityShortId = query["sid"] ?? ""
            cfg.realitySpiderX = query["spx"] ?? ""
        } else if sec == "none" {
            cfg.security = .none
        } else {
            cfg.security = .tls
            cfg.serverName = (query["sni"]?.isEmpty == false ? query["sni"]! : host)
            cfg.fingerprint = query["fp"] ?? "chrome"
            if let alpn = query["alpn"], !alpn.isEmpty {
                cfg.alpn = alpn
            }
            if let pcs = query["pcs"] ?? query["pinnedPeerCertSha256"] {
                cfg.pinnedPeerCertSha256 = pcs
            }
            if let vcn = query["vcn"] ?? query["verifyPeerCertByName"] {
                cfg.verifyPeerCertByName = vcn
            }
            if let ai = query["allowInsecure"]?.lowercased() {
                cfg.allowInsecure = (ai == "1" || ai == "true" || ai == "yes")
            }
        }

        let remark = components.fragment?.removingPercentEncoding ?? components.fragment
        let name = (remark?.isEmpty == false ? remark! : "\(host):\(port)")
        return ProxyNode(name: name, payload: .structured(cfg))
    }

    private static func parseShadowsocksLink(_ link: String) -> ProxyNode? {
        guard link.lowercased().hasPrefix("ss://") else { return nil }
        let body = String(link.dropFirst(5))
        let hashParts = body.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let beforeHash = String(hashParts[0])
        let remark = hashParts.count > 1 ? (String(hashParts[1]).removingPercentEncoding ?? String(hashParts[1])) : ""

        // Strip query string (plugin/ota etc.)
        let withoutQuery = String(beforeHash.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0])

        var method = ""
        var password = ""
        var host = ""
        var port = 0

        if withoutQuery.contains("@") {
            let atParts = withoutQuery.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
            guard atParts.count == 2 else { return nil }
            let userInfoRaw = String(atParts[0]).removingPercentEncoding ?? String(atParts[0])
            let hostPort = String(atParts[1])

            if let decodedUser = decodeBase64Flexible(userInfoRaw), decodedUser.contains(":") {
                let creds = decodedUser.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                method = String(creds[0])
                password = String(creds[1])
            } else if userInfoRaw.contains(":") {
                let creds = userInfoRaw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                method = String(creds[0])
                password = String(creds[1])
            } else {
                return nil
            }

            if let parsed = parseHostPort(hostPort) {
                host = parsed.host
                port = parsed.port
            } else {
                return nil
            }
        } else {
            // Legacy full base64: base64(method:password@host:port)
            guard let decoded = decodeBase64Flexible(withoutQuery) else { return nil }
            let atParts = decoded.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
            guard atParts.count == 2 else { return nil }
            let creds = String(atParts[0]).split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard creds.count == 2 else { return nil }
            method = String(creds[0])
            password = String(creds[1])
            guard let parsed = parseHostPort(String(atParts[1])) else { return nil }
            host = parsed.host
            port = parsed.port
        }

        guard !host.isEmpty, port > 0, !method.isEmpty else { return nil }
        var cfg = StructuredNodeConfig()
        cfg.proto = .shadowsocks
        cfg.address = host
        cfg.port = port
        cfg.ssMethod = method
        cfg.password = password

        let name = !remark.isEmpty ? remark : "\(host):\(port)"
        return ProxyNode(name: name, payload: .structured(cfg))
    }

    static func routingProfileFromDict(_ dict: [String: Any], fallbackName: String) -> RoutingProfile? {
        let source = (dict["settings"] as? [String: Any]) ?? dict
        guard let rawRules = source["rules"] as? [[String: Any]] else { return nil }
        let name = (source["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let strategy = (source["domainStrategy"] as? String) ?? "AsIs"

        var rules: [RoutingRule] = []
        var finalTarget: RoutingTarget = .main

        for (idx, raw) in rawRules.enumerated() {
            let outboundTag = raw["outboundTag"] as? String
            let balancerTag = raw["balancerTag"] as? String
            let target: RoutingTarget
            if outboundTag == "direct" {
                target = .direct
            } else if outboundTag == "decline" || outboundTag == "block" {
                target = .block
            } else if balancerTag != nil || outboundTag == "main" {
                target = .main
            } else {
                target = .main
            }

            let domains = stringArray(raw["domain"])
            let ips = stringArray(raw["ip"])
            let processes = stringArray(raw["process"])
            let port: String
            if let p = raw["port"] as? String {
                port = p
            } else if let p = raw["port"] as? Int {
                port = String(p)
            } else {
                port = ""
            }
            let network = (raw["network"] as? String) ?? ""
            let inboundTags = stringArray(raw["inboundTag"])
            let protocols = stringArray(raw["protocol"])

            let isCatchAll = idx == rawRules.count - 1
                && domains.isEmpty && ips.isEmpty && processes.isEmpty && inboundTags.isEmpty && protocols.isEmpty
                && (port == "0-65535" || port.isEmpty)
            if isCatchAll {
                finalTarget = target
                continue
            }

            if domains.isEmpty && ips.isEmpty && processes.isEmpty && port.isEmpty && network.isEmpty && inboundTags.isEmpty && protocols.isEmpty {
                continue
            }

            rules.append(RoutingRule(
                name: "",
                isEnabled: true,
                domains: domains,
                ips: ips,
                processes: processes,
                port: port,
                network: network,
                inboundTags: inboundTags,
                protocols: protocols,
                target: target
            ))
        }

        return RoutingProfile(
            name: (name?.isEmpty == false ? name! : fallbackName),
            isBuiltIn: false,
            domainStrategy: strategy,
            rules: rules,
            finalTarget: finalTarget
        )
    }

    // MARK: - Exporting

    static func exportShareLink(for node: ProxyNode) -> String? {
        guard case .structured(let cfg) = node.payload else { return nil }
        let encodedName = node.name.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? node.name
        switch cfg.proto {
        case .vless:
            var comps = URLComponents()
            comps.scheme = "vless"
            comps.user = cfg.userID
            comps.host = cfg.address
            comps.port = cfg.port
            var items: [URLQueryItem] = [
                URLQueryItem(name: "encryption", value: cfg.vlessEncryption.isEmpty ? "none" : cfg.vlessEncryption),
                URLQueryItem(name: "type", value: cfg.network.rawValue),
                URLQueryItem(name: "security", value: cfg.security.rawValue)
            ]
            if !cfg.vlessFlow.isEmpty {
                items.append(URLQueryItem(name: "flow", value: cfg.vlessFlow))
            }
            appendTransportAndSecurityQueryItems(cfg, to: &items)
            comps.queryItems = items
            comps.fragment = node.name
            return comps.string
        case .trojan:
            var comps = URLComponents()
            comps.scheme = "trojan"
            comps.user = cfg.password
            comps.host = cfg.address
            comps.port = cfg.port
            var items: [URLQueryItem] = [
                URLQueryItem(name: "type", value: cfg.network.rawValue),
                URLQueryItem(name: "security", value: cfg.security.rawValue)
            ]
            appendTransportAndSecurityQueryItems(cfg, to: &items)
            comps.queryItems = items
            comps.fragment = node.name
            return comps.string
        case .shadowsocks:
            let userInfo = Data("\(cfg.ssMethod):\(cfg.password)".utf8).base64EncodedString()
                .replacingOccurrences(of: "=", with: "")
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
            let hostStr = cfg.address.contains(":") ? "[\(cfg.address)]" : cfg.address
            return "ss://\(userInfo)@\(hostStr):\(cfg.port)#\(encodedName)"
        default:
            return nil
        }
    }

    private static func appendTransportAndSecurityQueryItems(_ cfg: StructuredNodeConfig, to items: inout [URLQueryItem]) {
        switch cfg.network {
        case .ws:
            if !cfg.wsPath.isEmpty { items.append(URLQueryItem(name: "path", value: cfg.wsPath)) }
            if !cfg.wsHost.isEmpty { items.append(URLQueryItem(name: "host", value: cfg.wsHost)) }
        case .xhttp:
            if !cfg.xhttpPath.isEmpty { items.append(URLQueryItem(name: "path", value: cfg.xhttpPath)) }
            if !cfg.xhttpHost.isEmpty { items.append(URLQueryItem(name: "host", value: cfg.xhttpHost)) }
            if !cfg.xhttpMode.isEmpty { items.append(URLQueryItem(name: "mode", value: cfg.xhttpMode)) }
        case .httpupgrade:
            if !cfg.httpUpgradePath.isEmpty { items.append(URLQueryItem(name: "path", value: cfg.httpUpgradePath)) }
            if !cfg.httpUpgradeHost.isEmpty { items.append(URLQueryItem(name: "host", value: cfg.httpUpgradeHost)) }
        case .grpc:
            if !cfg.grpcServiceName.isEmpty { items.append(URLQueryItem(name: "serviceName", value: cfg.grpcServiceName)) }
            if cfg.grpcMultiMode { items.append(URLQueryItem(name: "mode", value: "multi")) }
        default:
            break
        }
        switch cfg.security {
        case .tls:
            if !cfg.serverName.isEmpty { items.append(URLQueryItem(name: "sni", value: cfg.serverName)) }
            if !cfg.fingerprint.isEmpty { items.append(URLQueryItem(name: "fp", value: cfg.fingerprint)) }
            if !cfg.alpn.isEmpty { items.append(URLQueryItem(name: "alpn", value: cfg.alpn)) }
            if !cfg.pinnedPeerCertSha256.isEmpty { items.append(URLQueryItem(name: "pcs", value: cfg.pinnedPeerCertSha256)) }
            if !cfg.verifyPeerCertByName.isEmpty { items.append(URLQueryItem(name: "vcn", value: cfg.verifyPeerCertByName)) }
        case .reality:
            if !cfg.serverName.isEmpty { items.append(URLQueryItem(name: "sni", value: cfg.serverName)) }
            if !cfg.fingerprint.isEmpty { items.append(URLQueryItem(name: "fp", value: cfg.fingerprint)) }
            if !cfg.realityPublicKey.isEmpty { items.append(URLQueryItem(name: "pbk", value: cfg.realityPublicKey)) }
            if !cfg.realityShortId.isEmpty { items.append(URLQueryItem(name: "sid", value: cfg.realityShortId)) }
            if !cfg.realitySpiderX.isEmpty { items.append(URLQueryItem(name: "spx", value: cfg.realitySpiderX)) }
        case .none:
            break
        }
    }

    static func exportOutboundJSON(for node: ProxyNode) -> String {
        switch node.payload {
        case .rawOutboundJSON(let json):
            return json
        case .fullConfigFile(let path):
            return (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        case .structured:
            let dict = ConfigBuilder.buildOutboundDictionary(for: node, tag: node.name)
            if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                return text
            }
            return "{}"
        }
    }

    // MARK: - Helpers

    static func decodeBase64Flexible(_ raw: String) -> String? {
        var cleaned = raw
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = cleaned.count % 4
        if remainder > 0 {
            cleaned.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters),
              let string = String(data: data, encoding: .utf8),
              !string.isEmpty else {
            return nil
        }
        return string
    }

    private static func parseHostPort(_ raw: String) -> (host: String, port: Int)? {
        if raw.hasPrefix("[") {
            guard let closeIdx = raw.firstIndex(of: "]") else { return nil }
            let host = String(raw[raw.index(after: raw.startIndex)..<closeIdx])
            let after = raw[raw.index(after: closeIdx)...]
            guard after.hasPrefix(":"), let port = Int(after.dropFirst()), port > 0, port <= 65535 else {
                return nil
            }
            return (host, port)
        }
        let parts = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let port = Int(parts[1]), port > 0, port <= 65535 else {
            return nil
        }
        return (String(parts[0]), port)
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let i = any as? Int { return i }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s) }
        return nil
    }

    private static func stringArray(_ any: Any?) -> [String] {
        if let arr = any as? [String] { return arr }
        if let s = any as? String, !s.isEmpty { return [s] }
        return []
    }
}
