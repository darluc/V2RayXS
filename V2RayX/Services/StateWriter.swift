import Foundation

/// Admit snapshots on the main actor; encode and commit them in FIFO order.
@MainActor
final class StateWriter {
    private let queue = DispatchQueue(label: "com.v2rayxs.persistence", qos: .utility)
    private var pending: Task<Void, Never>?

    func save(_ state: AppStateV2, to url: URL, immediately: Bool = false) {
        pending?.cancel()
        let write = DispatchWorkItem {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(state).write(to: url, options: .atomic)
            } catch {
                NSLog("Failed to save state_v2.json: \(error)")
            }
        }
        if immediately {
            pending = nil
            queue.async(execute: write)
        } else {
            pending = Task { [queue] in
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                queue.async(execute: write)
            }
        }
    }

    func drain() async {
        await pending?.value
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }
}
