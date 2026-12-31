import Foundation
import Network

enum LatencyProbeService {
    // All completions (including the timeout) run on this queue. Sharing it
    // avoids allocating a separate DispatchQueue and lock for each endpoint.
    private static let callbacks = DispatchQueue(label: "com.v2rayxs.ping")

    private final class PendingProbe: @unchecked Sendable {
        private var continuation: CheckedContinuation<Int?, Never>?
        init(_ continuation: CheckedContinuation<Int?, Never>) { self.continuation = continuation }

        func finish(_ value: Int?, connection: NWConnection) {
            dispatchPrecondition(condition: .onQueue(callbacks))
            guard let continuation else { return }
            self.continuation = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            continuation.resume(returning: value)
        }
    }

    static func probeAll(nodes: [ProxyNode], maxConcurrency: Int = 8) async -> [UUID: Int?] {
        let targets: [(UUID, String, Int)] = nodes.compactMap { node in
            guard !node.isFullConfigFile, let ep = node.endpoint else { return nil }
            return (node.id, ep.host, ep.port)
        }
        var results: [UUID: Int?] = [:]
        await withTaskGroup(of: (UUID, Int?).self) { group in
            var index = 0
            let initial = min(maxConcurrency, targets.count)
            for _ in 0..<initial {
                let target = targets[index]
                index += 1
                group.addTask {
                    let ms = await tcpConnectLatency(host: target.1, port: target.2, timeoutSeconds: 3.0)
                    return (target.0, ms)
                }
            }
            for await (id, ms) in group {
                results[id] = ms
                if index < targets.count {
                    let next = targets[index]
                    index += 1
                    group.addTask {
                        let ms = await tcpConnectLatency(host: next.1, port: next.2, timeoutSeconds: 3.0)
                        return (next.0, ms)
                    }
                }
            }
        }
        return results
    }

    static func tcpConnectLatency(host: String, port: Int, timeoutSeconds: TimeInterval = 3.0) async -> Int? {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0, port <= 65535 else {
            return nil
        }
        let start = CFAbsoluteTimeGetCurrent()
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)

        return await withCheckedContinuation { continuation in
            let pending = PendingProbe(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let elapsed = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
                    pending.finish(max(1, elapsed), connection: connection)
                case .failed, .cancelled:
                    pending.finish(nil, connection: connection)
                default:
                    break
                }
            }

            connection.start(queue: callbacks)
            callbacks.asyncAfter(deadline: .now() + timeoutSeconds) { [weak connection] in
                if let connection { pending.finish(nil, connection: connection) }
            }
        }
    }
}
