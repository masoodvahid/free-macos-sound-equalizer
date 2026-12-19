import AppKit
import Foundation

enum AppInfo {
    static let repoOwner = "masoodvahid"
    static let repoName = "free-macos-sound-equalizer"
    static let repoURL = URL(string: "https://github.com/\(repoOwner)/\(repoName)")!
    static let issuesURL = URL(string: "https://github.com/\(repoOwner)/\(repoName)/issues")!
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest")!

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }
}

/// Checks GitHub Releases for a newer version and can install it in place.
///
/// Release convention (see .github/workflows/release.yml): tag `vX.Y.Z` with a `SoundEqualizer.zip`
/// asset containing `Sound Equalizer.app`.
@MainActor
final class UpdateChecker: ObservableObject {
    struct Release: Equatable {
        let version: String
        let pageURL: URL
        let zipURL: URL?
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case installing
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    private let lastCheckKey = "updates.lastCheck"
    private let checkInterval: TimeInterval = 24 * 60 * 60

    /// Silent background check, at most once a day.
    func checkIfDue() {
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        guard Date().timeIntervalSince1970 - last > checkInterval else { return }
        Task { await check(userInitiated: false) }
    }

    func check(userInitiated: Bool = true) async {
        if case .installing = state { return }
        state = .checking
        do {
            var request = URLRequest(url: AppInfo.latestReleaseAPI)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("SoundEqualizer/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 15

            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)

            if status == 404 { // no release published yet
                state = .upToDate
                return
            }
            guard status == 200 else { throw UpdateError.http(status) }

            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let release = try decoder.decode(GitHubRelease.self, from: data)
            let remoteVersion = Self.normalized(release.tagName)

            if Self.isVersion(remoteVersion, newerThan: AppInfo.version) {
                let zip = release.assets.first { $0.name.lowercased().hasSuffix(".zip") }?.browserDownloadUrl
                state = .available(Release(version: remoteVersion, pageURL: release.htmlUrl, zipURL: zip))
            } else {
                state = .upToDate
            }
        } catch {
            state = userInitiated ? .failed("Update check failed: \(error.localizedDescription)") : .idle
        }
    }

    /// Downloads the release zip, swaps the app bundle after we quit, and relaunches.
    /// Falls back to opening the release page when automatic install is not possible.
    func install(_ release: Release) async {
        guard let zipURL = release.zipURL else {
            NSWorkspace.shared.open(release.pageURL)
            return
        }
        state = .installing
        do {
            let currentApp = Bundle.main.bundleURL
            guard currentApp.pathExtension == "app" else { throw UpdateError.notBundled }
            guard FileManager.default.isWritableFile(atPath: currentApp.deletingLastPathComponent().path) else {
                throw UpdateError.notWritable(currentApp.deletingLastPathComponent().path)
            }

            let (downloaded, response) = try await URLSession.shared.download(from: zipURL)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw UpdateError.http(status) }

            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("SoundEqualizer-update-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            let zipFile = workDir.appendingPathComponent("update.zip")
            try FileManager.default.moveItem(at: downloaded, to: zipFile)

            let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
            try await Self.runTool("/usr/bin/ditto", ["-x", "-k", zipFile.path, extractDir.path])

            let newApp = try FileManager.default
                .contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "app" }
            guard let newApp,
                  let newBundle = Bundle(url: newApp),
                  newBundle.bundleIdentifier == Bundle.main.bundleIdentifier else {
                throw UpdateError.invalidPackage
            }

            try relaunch(replacing: currentApp, with: newApp, workDir: workDir)
        } catch {
            state = .failed("Update failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Private

    /// A tiny shell helper waits for this process to exit, swaps the bundle (keeping a backup
    /// until the move succeeds), and opens the new version.
    private func relaunch(replacing oldApp: URL, with newApp: URL, workDir: URL) throws {
        let script = """
        #!/bin/sh
        PID="$1"; OLD="$2"; NEW="$3"
        while kill -0 "$PID" 2>/dev/null; do sleep 0.2; done
        BACKUP="$OLD.update-backup"
        rm -rf "$BACKUP"
        mv "$OLD" "$BACKUP" || { open "$OLD"; exit 1; }
        if mv "$NEW" "$OLD"; then
            rm -rf "$BACKUP"
        else
            mv "$BACKUP" "$OLD"
        fi
        xattr -dr com.apple.quarantine "$OLD" 2>/dev/null
        open "$OLD"
        """
        let scriptURL = workDir.appendingPathComponent("install.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [scriptURL.path, String(ProcessInfo.processInfo.processIdentifier), oldApp.path, newApp.path]
        try process.run()

        NSApp.terminate(nil)
    }

    private static func runTool(_ path: String, _ arguments: [String]) async throws {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw UpdateError.toolFailed(path) }
        }.value
    }

    static func normalized(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
    }

    /// Numeric dotted-version comparison ("1.10.0" > "1.9.3"). Pre-release suffixes are ignored.
    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            normalized(v).split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadUrl: URL
    }

    let tagName: String
    let htmlUrl: URL
    let assets: [Asset]
}

enum UpdateError: LocalizedError {
    case http(Int)
    case notBundled
    case notWritable(String)
    case invalidPackage
    case toolFailed(String)

    var errorDescription: String? {
        switch self {
        case .http(let code): return "GitHub responded with HTTP \(code)."
        case .notBundled: return "Sound Equalizer is not running from an .app bundle."
        case .notWritable(let path): return "No write permission for \(path). Download the update manually."
        case .invalidPackage: return "The downloaded release does not contain a valid Sound Equalizer.app."
        case .toolFailed(let tool): return "\(tool) failed."
        }
    }
}
