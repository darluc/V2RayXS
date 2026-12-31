// swiftc -O V2RayX/Models/DomainModels.swift V2RayX/Services/{ConfigBuilder,StateWriter}.swift Tests/PerformanceTests.swift -o /tmp/performance-tests
import Foundation
import Combine

// Only the ObjC mode enum is needed by these standalone Swift model tests.
enum VXProxyMode { case manual, PAC, global, TUN }

@main
enum PerformanceTests {
    final class Store: ObservableObject {
        @Published var state = AppStateV2.emptyDefault()
    }

    @MainActor static func main() async throws {
        let store = Store()
        let nodes = (0..<1000).map { ProxyNode(name: "HK-\($0)", payload: .structured(StructuredNodeConfig())) }
        store.state.providers[0].nodes = nodes
        var notifications = 0
        let subscription = store.objectWillChange.sink { notifications += 1 }
        var results = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, Optional(42)) })
        var timings: [Double] = []
        for i in 1...5 {
            for node in nodes { results[node.id] = i }
            let start = DispatchTime.now().uptimeNanoseconds
            var next = store.state
            precondition(next.mergeLatencies(results, providerID: nil))
            store.state = next
            timings.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            precondition(notifications == i)
        }
        subscription.cancel()
        print("1,000 latency updates: median \(timings.sorted()[2]) ms, one publication per batch")
        var state = store.state
        precondition(!state.mergeLatencies(results, providerID: nil))
        let failed: [UUID: Int?] = [nodes[0].id: nil]
        precondition(!state.mergeLatencies(failed, providerID: UUID()))
        precondition(state.mergeLatencies(failed, providerID: state.providers[0].id))
        precondition(state.providers[0].nodes[0].latencyMs == nil && state.providers[0].nodes[1].latencyMs == 5)

        var group = state.routingGroups[0]
        group.nameFilter = "^hk-[12]$"
        precondition(state.resolveMembers(for: group).map(\.name) == ["HK-1", "HK-2"])
        state.providers[0].isEnabled = false
        precondition(state.resolveMembers(for: group).isEmpty)
        group.explicitNodeIDs = [nodes[2].id, nodes[1].id, nodes[2].id]
        precondition(state.resolveMembers(for: group).map(\.name) == ["HK-1", "HK-2"])
        state.providers[0].isEnabled = true
        state.routingGroups = [group]
        let rule = RoutingRule(port: "443", target: .group(group.id))
        state.routingProfiles = [RoutingProfile(name: "Test", rules: [rule], finalTarget: .main)]
        var normalized = 0
        let compiled = ConfigBuilder.compile(state: state, logDirPath: "/tmp", allocatedTunName: nil) {
            normalized += 1
            return $0
        }
        precondition(normalized == 2)
        let root = try JSONSerialization.jsonObject(with: compiled.configData) as! [String: Any]
        let routing = root["routing"] as! [String: Any]
        let balancers = routing["balancers"] as! [[String: Any]]
        let rules = routing["rules"] as! [[String: Any]]
        precondition(balancers.count == 1 && rules.count == 2)
        let tag = balancers[0]["tag"] as! String
        precondition(rules.allSatisfy { $0["balancerTag"] as? String == tag })
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let url = temp.appendingPathComponent("state.json")
        let writer = StateWriter()
        writer.save(state, to: url, immediately: true)
        for port in 2000...2050 {
            state.settings.httpPort = port
            writer.save(state, to: url)
        }
        await writer.drain()
        func readPort() throws -> Int {
            try JSONDecoder().decode(AppStateV2.self, from: Data(contentsOf: url)).settings.httpPort
        }
        let lastPort = try readPort()
        precondition(lastPort == 2050)
        writer.save(state, to: url)
        state.settings.httpPort = 3000
        writer.save(state, to: url, immediately: true)
        await writer.drain()
        try await Task.sleep(nanoseconds: 300_000_000)
        let finalPort = try readPort()
        precondition(finalPort == 3000)
        print("Latency merge, member filtering, repeated route and save ordering checks passed")
    }
}
