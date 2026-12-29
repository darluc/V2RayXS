import Foundation

enum SubscriptionService {
    struct UpdateOutcome {
        let providerID: UUID
        let nodes: [ProxyNode]
        let warnings: [String]
        let errorMessage: String?
    }

    static func fetch(provider: Provider) async -> UpdateOutcome {
        guard provider.kind == .subscription,
              let rawURL = provider.subscriptionURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: rawURL) else {
            return UpdateOutcome(providerID: provider.id, nodes: provider.nodes, warnings: [], errorMessage: "Invalid subscription URL.")
        }

        do {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("V2RayXS/2.0", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return UpdateOutcome(providerID: provider.id, nodes: provider.nodes, warnings: [], errorMessage: "HTTP \(http.statusCode)")
            }
            guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
                return UpdateOutcome(providerID: provider.id, nodes: provider.nodes, warnings: [], errorMessage: "Empty subscription response.")
            }

            let parsed = NodeLinkImporter.parseAnyInput(text)
            if parsed.nodes.isEmpty {
                return UpdateOutcome(providerID: provider.id, nodes: provider.nodes, warnings: parsed.warnings, errorMessage: "No supported nodes found.")
            }

            let merged = reconcileNodeIDs(existing: provider.nodes, incoming: parsed.nodes)
            return UpdateOutcome(providerID: provider.id, nodes: merged, warnings: parsed.warnings, errorMessage: nil)
        } catch {
            return UpdateOutcome(providerID: provider.id, nodes: provider.nodes, warnings: [], errorMessage: error.localizedDescription)
        }
    }

    private static func reconcileNodeIDs(existing: [ProxyNode], incoming: [ProxyNode]) -> [ProxyNode] {
        func key(for node: ProxyNode) -> String {
            let ep = node.endpoint
            return "\(node.name)|\(ep?.host ?? "")|\(ep?.port ?? 0)|\(node.protocolBadge)"
        }
        var existingByKey: [String: UUID] = [:]
        for node in existing {
            existingByKey[key(for: node)] = node.id
        }
        return incoming.map { node in
            var copy = node
            if let oldID = existingByKey[key(for: node)] {
                copy.id = oldID
            }
            return copy
        }
    }
}
