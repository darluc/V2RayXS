import Foundation
import Network

enum LatencyProbeService {
    static func probeAll(nodes: [ProxyNode], maxConcurrency: Int = 8) async -> [UUID: Int?] {
        let targets: [(UUID, String, Int)] = nodes.compactMap { node in
            guard let ep = node.endpoint else { return nil }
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
            let lock = NSLock()
            var finished = false

            func finish(_ value: Int?) {
                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }
                finished = true
                lock.unlock()
                connection.cancel()
                continuation.resume(returning: value)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let elapsed = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
                    finish(max(1, elapsed))
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }

            let queue = DispatchQueue(label: "com.v2rayxs.ping.\(UUID().uuidString)")
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                finish(nil)
            }
        }
    }
}
