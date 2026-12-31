import Foundation
import CryptoKit
import Security
import LocalAuthentication

enum CoreUpdater {
    struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let digest: String?
        }
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    enum Failure: LocalizedError {
        case rejected(String)
        case incompatible(String, String)

        var errorDescription: String? {
            switch self {
            case .rejected(let reason): return reason
            case .incompatible(let version, let reason):
                return "Xray \(version) is incompatible. \(reason) Keeping the current core."
            }
        }
    }

    #if arch(arm64)
    static let architecture = "arm64-v8a"
    #else
    static let architecture = "64"
    #endif
    static let assetName = "Xray-macos-\(architecture).zip"
    private static let files = ["xray", "geoip.dat", "geosite.dat"]
    private static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/V2RayXS/OfficialCores/\(architecture)")

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // Store trusted hashes outside the writable core directory. A file drop alone
    // must never select an executable, even on an offline launch.
    struct Receipt: Codable {
        let version: String
        let id: UUID
        let hashes: [String]
        var directory: URL { root.appendingPathComponent(id.uuidString) }
        var executable: String { directory.appendingPathComponent("xray").path }
    }

    private static var key: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "V2RayXS.OfficialCore",
         kSecAttrAccount as String: architecture]
    }

    private static func hashes(in directory: URL) throws -> [String] {
        try files.map { try digest(Data(contentsOf: directory.appendingPathComponent($0))) }
    }

    static func installed(newerThan bundled: String) -> Receipt? {
        var query = key
        query[kSecReturnData as String] = true
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              receipt.version.compare(bundled, options: .numeric) == .orderedDescending,
              FileManager.default.isExecutableFile(atPath: receipt.executable),
              (try? hashes(in: receipt.directory)) == receipt.hashes else { return nil }
        return receipt
    }

    private static func save(_ receipt: Receipt) throws {
        let attributes = [kSecValueData as String: try JSONEncoder().encode(receipt)]
        var status = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(key.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.rejected("Could not save core verification in Keychain (\(status)).") }
    }

    static func updateAsset(_ release: Release, current: String) throws -> (version: String, hash: String)? {
        guard !release.draft, !release.prerelease,
              release.tag_name.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+\z"#, options: .regularExpression) != nil else {
            throw Failure.rejected("Invalid stable release metadata.")
        }
        let version = String(release.tag_name.dropFirst())
        guard version.compare(current, options: .numeric) == .orderedDescending else { return nil }
        guard let asset = release.assets.first(where: { $0.name == assetName }) else {
            throw Failure.incompatible(version, "No macOS build for \(architecture).")
        }
        guard let digest = asset.digest, digest.range(of: #"^sha256:[a-f0-9]{64}\z"#, options: .regularExpression) != nil else {
            throw Failure.rejected("Xray \(version) has no valid GitHub SHA-256 digest.")
        }
        return (version, String(digest.dropFirst(7)))
    }

    private static func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https" else {
            throw Failure.rejected("GitHub request failed (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        return data
    }

    static func check(current: String, config: @MainActor () async -> Data) async throws -> Receipt? {
        let metadata = try await fetch(URL(string: "https://api.github.com/repos/XTLS/Xray-core/releases/latest")!)
        let release = try JSONDecoder().decode(Release.self, from: metadata)
        guard let update = try updateAsset(release, current: current) else { return nil }
        let url = URL(string: "https://github.com/XTLS/Xray-core/releases/download/v\(update.version)/\(assetName)")!
        let archive = try await fetch(url)
        guard digest(archive) == update.hash else { throw Failure.rejected("Xray \(update.version) failed SHA-256 verification.") }
        let id = UUID()
        let directory = root.appendingPathComponent(id.uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var committed = false
        defer { if !committed { try? fm.removeItem(at: directory) } }
        let zip = directory.appendingPathComponent("core.zip")
        try archive.write(to: zip)
        _ = try run("/usr/bin/unzip", ["-q", zip.path] + files + ["-d", directory.path], in: directory)
        try fm.removeItem(at: zip)
        let receipt = Receipt(version: update.version, id: id, hashes: try hashes(in: directory))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: receipt.executable)
        let snapshot = await config()
        try validate(receipt.executable, version: update.version, directory: directory, config: snapshot)
        try save(receipt)
        committed = true
        return receipt
    }

    static func validate(_ binary: String, version: String, directory: URL, config: Data) throws {
        let input = directory.appendingPathComponent("test-\(UUID().uuidString).json")
        try config.write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        do {
            let line = try run(binary, ["-version"], in: directory)
            guard line.hasPrefix("Xray \(version) ") else { throw Failure.rejected("Unexpected version output.") }
            _ = try run(binary, ["-test", "-config", input.path], in: directory)
        } catch {
            throw Failure.incompatible(version, error.localizedDescription)
        }
    }

    // Use a file so verbose diagnostics cannot fill a pipe and stall validation.
    private static func run(_ path: String, _ arguments: [String], in directory: URL) throws -> String {
        let log = directory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: log)
        defer { try? FileManager.default.removeItem(at: log) }
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        task.environment = ["XRAY_LOCATION_ASSET": directory.path]
        task.standardOutput = handle
        task.standardError = handle
        task.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in done.signal() }
        try task.run()
        if done.wait(timeout: .now() + 20) == .timedOut {
            if task.isRunning { task.terminate() }
            throw Failure.rejected("\(arguments[0]) timed out.")
        }
        guard task.terminationStatus == 0 else {
            // Config diagnostics can contain credentials. Keep them out of alerts.
            if arguments.first == "-test" {
                throw Failure.rejected("The new core rejected your current configuration (exit \(task.terminationStatus)). Check the configuration and try again.")
            }
            throw Failure.rejected("\(arguments[0]) failed (exit \(task.terminationStatus)).")
        }
        return String(decoding: try Data(contentsOf: log), as: UTF8.self)
    }
}
