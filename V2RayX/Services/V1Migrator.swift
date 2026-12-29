import Foundation

enum V1Migrator {
    static func migrateIfNeeded(from defaults: UserDefaults = .standard) -> AppStateV2? {
        // Detect presence of legacy v1 settings
        let hasV1Keys = defaults.object(forKey: "profiles") != nil
            || defaults.object(forKey: "customOutbounds") != nil
            || defaults.object(forKey: "subscriptions") != nil
            || defaults.object(forKey: "cusProfiles") != nil
            || defaults.object(forKey: "routingRuleSets") != nil
            || defaults.object(forKey: "appStatus") != nil
        guard hasV1Keys else { return nil }

        let encryptionEnabled = defaults.bool(forKey: "enableEncryption")
        var state = AppStateV2.emptyDefault()
        var providers: [Provider] = []
        var manualNodes: [ProxyNode] = []

        if !encryptionEnabled {
            if let profiles = defaults.array(forKey: "profiles") as? [[String: Any]] {
                for dict in profiles {
                    if let node = NodeLinkImporter.nodeFromOutboundDict(dict, fallbackName: "Migrated Node") {
                        manualNodes.append(node)
                    }
                }
            }
            if let customOutbounds = defaults.array(forKey: "customOutbounds") as? [[String: Any]] {
                for dict in customOutbounds {
                    if let node = NodeLinkImporter.nodeFromOutboundDict(dict, fallbackName: "Custom Outbound") {
                        manualNodes.append(node)
                    }
                }
            }
        }

        if !manualNodes.isEmpty {
            providers.append(Provider(name: "Local Nodes", kind: .manual, nodes: manualNodes))
        } else {
            providers.append(Provider(name: "Local Nodes", kind: .manual, nodes: []))
        }

        if !encryptionEnabled, let subs = defaults.stringArray(forKey: "subscriptions") {
            for (index, rawURL) in subs.enumerated() {
                let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !url.isEmpty, url.lowercased().hasPrefix("http") else { continue }
                let host = URL(string: url)?.host ?? "Subscription \(index + 1)"
                providers.append(Provider(
                    name: host,
                    kind: .subscription,
                    subscriptionURL: url,
                    isEnabled: true,
                    autoUpdateOnLaunch: true,
                    nodes: []
                ))
            }
        }

        var customConfigNodes: [ProxyNode] = []
        if let cusProfiles = defaults.stringArray(forKey: "cusProfiles") {
            for path in cusProfiles where !path.isEmpty {
                let name = URL(fileURLWithPath: path).lastPathComponent
                customConfigNodes.append(ProxyNode(name: name, payload: .fullConfigFile(path)))
            }
        }
        if !customConfigNodes.isEmpty {
            providers.append(Provider(name: "Custom Configs", kind: .customConfigFiles, nodes: customConfigNodes))
        }

        state.providers = providers

        // Routing Profiles (keep 3 built-ins + migrate any custom rule sets)
        var routingProfiles = RoutingProfile.defaultBuiltIns()
        let builtInNames = Set(["bypasscn_private_apple", "all_to_main", "all_to_direct"])
        var legacyIndexToProfileID: [Int: UUID] = [:]

        if let ruleSets = defaults.array(forKey: "routingRuleSets") as? [[String: Any]] {
            for (idx, set) in ruleSets.enumerated() {
                let name = (set["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if name == "bypasscn_private_apple" {
                    legacyIndexToProfileID[idx] = RoutingProfile.builtInBypassID
                } else if name == "all_to_main" {
                    legacyIndexToProfileID[idx] = RoutingProfile.builtInGlobalID
                } else if name == "all_to_direct" {
                    legacyIndexToProfileID[idx] = RoutingProfile.builtInDirectID
                } else if !builtInNames.contains(name),
                          let migrated = NodeLinkImporter.routingProfileFromDict(set, fallbackName: name.isEmpty ? "Rule Set \(idx + 1)" : name) {
                    routingProfiles.append(migrated)
                    legacyIndexToProfileID[idx] = migrated.id
                }
            }
        }
        state.routingProfiles = routingProfiles

        // Settings
        if let localPort = defaults.object(forKey: "localPort") as? Int, localPort > 0 {
            state.settings.socksPort = localPort
        }
        if let httpPort = defaults.object(forKey: "httpPort") as? Int, httpPort > 0 {
            state.settings.httpPort = httpPort
        }
        state.settings.udpSupport = defaults.bool(forKey: "udpSupport")
        state.settings.shareOverLan = defaults.bool(forKey: "shareOverLan")
        state.settings.useNativeXrayTun = defaults.bool(forKey: "useXrayTun")
        state.settings.restoreSystemProxyOnStop = defaults.bool(forKey: "enableRestore")
        if let logLevel = defaults.string(forKey: "logLevel"), !logLevel.isEmpty {
            state.settings.logLevel = logLevel
        }
        if let dnsString = defaults.string(forKey: "dnsString"), !dnsString.isEmpty {
            let parsed = dnsString.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !parsed.isEmpty { state.settings.dnsServers = parsed }
        }

        if let appStatus = defaults.dictionary(forKey: "appStatus") {
            state.settings.proxyEnabled = (appStatus["proxyState"] as? Bool) ?? false
            if let modeRaw = appStatus["proxyMode"] as? Int, let vxMode = VXProxyMode(rawValue: modeRaw) {
                state.settings.proxyMode = ProxyModeChoice(vxMode: vxMode)
            }
            if let pac = appStatus["selectedPacFileName"] as? String, !pac.isEmpty {
                state.settings.selectedPacFileName = pac
            }
            if let ruleIdx = appStatus["selectedRoutingSet"] as? Int, let mappedID = legacyIndexToProfileID[ruleIdx] {
                state.settings.activeRoutingProfileID = mappedID
            }

            let useMultiple = (appStatus["useMultipleServer"] as? Bool) ?? false
            let useCus = (appStatus["useCusProfile"] as? Bool) ?? false
            let serverIdx = (appStatus["selectedServerIndex"] as? Int) ?? 0
            let cusIdx = (appStatus["selectedCusServerIndex"] as? Int) ?? 0

            if useMultiple, let firstGroup = state.routingGroups.first {
                state.settings.primaryTarget = .group(firstGroup.id)
            } else if useCus, cusIdx >= 0, cusIdx < customConfigNodes.count {
                state.settings.primaryTarget = .node(customConfigNodes[cusIdx].id)
            } else if serverIdx >= 0, serverIdx < manualNodes.count {
                state.settings.primaryTarget = .node(manualNodes[serverIdx].id)
            } else if let firstNode = manualNodes.first {
                state.settings.primaryTarget = .node(firstNode.id)
            }
        } else if let firstNode = manualNodes.first {
            state.settings.primaryTarget = .node(firstNode.id)
        }

        return state
    }
}
