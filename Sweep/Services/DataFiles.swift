import CryptoKit
import Foundation

/// Where the app's street data lives: the copy shipped in the app, or a newer set downloaded since.
///
/// The data (block sides, rules, ticket rates) changes a few times a year at most, so it ships in
/// the app. `checkForUpdate` compares the version on hand with a small manifest on a server and
/// downloads a newer set when there is one; the new set is used from the next launch.
enum DataFiles {
    /// Where the manifest is published: a static file on the gxlabs website. The `v1` in the path is
    /// the data format this app version reads, so a future format gets its own path and older app
    /// versions keep working. A manifest with version 0 and no files means "nothing newer yet".
    ///
    /// Manifest: `{"version": 20270301, "files": [{"name": "sweep.gpkg", "url": "https://…", "sha256": "…"}, …]}`
    static let manifestURL: URL? = URL(string: "https://www.gxlabs.co/sweep-nyc/data/v1/manifest.json")

    private static let versionKey = "sweep.data.version"
    private static let checkedKey = "sweep.data.checkedAt"

    struct Manifest: Decodable {
        struct File: Decodable { var name: String; var url: URL; var sha256: String }
        var version: Int
        var files: [File]
    }

    /// Version of the data shipped inside the app.
    static var bundledVersion: Int {
        struct Info: Decodable { var version: Int }
        guard let url = Bundle.main.url(forResource: "data", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let info = try? JSONDecoder().decode(Info.self, from: data) else { return 0 }
        return info.version
    }

    /// Version of the downloaded set, when it is newer than the app's own.
    private static var downloadedVersion: Int? {
        let version = UserDefaults.standard.integer(forKey: versionKey)
        return version > bundledVersion ? version : nil
    }

    /// The version in use.
    static var version: Int { downloadedVersion ?? bundledVersion }

    private static func folder(_ version: Int) -> URL {
        URL.applicationSupportDirectory.appending(path: "data-\(version)", directoryHint: .isDirectory)
    }

    /// The newest copy of a data file: downloaded if there is one, otherwise the one in the app.
    static func url(_ name: String) -> URL? {
        if let version = downloadedVersion {
            let url = folder(version).appending(path: name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        return Bundle.main.url(forResource: parts[0], withExtension: parts.count > 1 ? parts[1] : nil)
    }

    /// Looks for newer data at most once a week. Returns the new version when one was downloaded.
    @discardableResult
    static func checkForUpdate(force: Bool = false, manifest manifestURL: URL? = manifestURL) async -> Int? {
        guard let manifestURL else { return nil }
        let defaults = UserDefaults.standard
        let last = defaults.double(forKey: checkedKey)
        guard force || Date().timeIntervalSince1970 - last > 7 * 86_400 else { return nil }
        defaults.set(Date().timeIntervalSince1970, forKey: checkedKey)
        do {
            let manifest = try await HTTP.json(Manifest.self, from: manifestURL)
            guard manifest.version > version, !manifest.files.isEmpty else { return nil }
            let target = folder(manifest.version)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            for file in manifest.files {
                // Plain file names only, and every file must match its published hash.
                guard file.name == URL(fileURLWithPath: file.name).lastPathComponent else { throw URLError(.badURL) }
                let (data, response) = try await URLSession.shared.data(from: file.url)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == file.sha256.lowercased()
                else { throw URLError(.cannotDecodeContentData) }
                try data.write(to: target.appending(path: file.name), options: .atomic)
            }
            let previous = downloadedVersion
            defaults.set(manifest.version, forKey: versionKey)
            if let previous { try? FileManager.default.removeItem(at: folder(previous)) }
            return manifest.version
        } catch {
            // A half-downloaded set is never switched to; the next check starts it over.
            return nil
        }
    }
}
