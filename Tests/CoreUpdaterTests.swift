import Foundation

// swiftc V2RayX/Services/CoreUpdater.swift Tests/CoreUpdaterTests.swift -o /tmp/core-tests
// /tmp/core-tests "$PWD/xray-core-bin/xray"
@main
enum CoreUpdaterTests {
    static func main() throws {
        let hash = String(repeating: "a", count: 64)
        func release(_ assets: [CoreUpdater.Release.Asset]) -> CoreUpdater.Release {
            .init(tag_name: "v26.12.22", draft: false, prerelease: false, assets: assets)
        }
        let latest = release([.init(name: CoreUpdater.assetName, digest: "sha256:" + hash)])
        let update = try CoreUpdater.updateAsset(latest, current: "26.9.9")
        precondition(update?.hash == hash)
        for version in ["26.12.22", "27.1.1"] {
            let candidate = try CoreUpdater.updateAsset(latest, current: version)
            precondition(candidate == nil)
        }
        do {
            _ = try CoreUpdater.updateAsset(release([]), current: "26.1.1")
            fatalError("Missing architecture accepted")
        } catch CoreUpdater.Failure.incompatible { }
        do {
            _ = try CoreUpdater.updateAsset(release([.init(name: CoreUpdater.assetName, digest: nil)]), current: "26.1.1")
            fatalError("Missing digest accepted")
        } catch CoreUpdater.Failure.rejected { }

        let binary = CommandLine.arguments[1]
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        let valid = Data(#"{"outbounds":[{"protocol":"freedom"}]}"#.utf8)
        try CoreUpdater.validate(binary, version: "26.12.22", directory: temp, config: valid)
        for (version, config) in [("27.1.1", valid), ("26.12.22", Data("{".utf8))] {
            do {
                try CoreUpdater.validate(binary, version: version, directory: temp, config: config)
                fatalError("Invalid version or config accepted")
            } catch CoreUpdater.Failure.incompatible { }
        }
        let leftovers = try fm.contentsOfDirectory(atPath: temp.path)
        precondition(leftovers.isEmpty)
        print("Core update checks passed")
    }
}
