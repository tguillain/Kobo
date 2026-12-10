import Foundation

/// Updates from the GitHub Releases of a public repository, over HTTPS: no GitHub account or CLI needed.
/// The release carries a zip named "<appName>-<version>.zip"; the new app must be signed like the running one.
public struct GitHubReleaseChannel: UpdateChannel {
    private static let ditto = "/usr/bin/ditto"
    private static let codesign = "/usr/bin/codesign"
    private static let shell = "/bin/zsh"

    struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: URL

            private enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let name: String?
        let assets: [Asset]

        private enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case assets
        }
    }

    private let repository: String
    private let appName: String
    private let currentVersion: String
    private let appURL: URL
    private let processIdentifier: Int32
    private let workDirectory: URL
    private let runner: any CommandRunner

    public init(
        repository: String,
        appName: String,
        currentVersion: String,
        appURL: URL,
        processIdentifier: Int32 = ProcessInfo.processInfo.processIdentifier,
        workDirectory: URL? = nil,
        runner: any CommandRunner = ProcessCommandRunner()
    ) {
        self.repository = repository
        self.appName = appName
        self.currentVersion = currentVersion
        self.appURL = appURL
        self.processIdentifier = processIdentifier
        self.workDirectory = workDirectory ?? FileManager.default.temporaryDirectory.appending(path: "\(appName)Update", directoryHint: .isDirectory)
        self.runner = runner
    }

    public func latestUpdate() async throws -> AvailableUpdate? {
        let release = try await latestRelease()
        guard
            let latest = ReleaseVersion(release.tagName),
            let current = ReleaseVersion(currentVersion),
            current < latest
        else {
            return nil
        }
        return AvailableUpdate(identifier: release.tagName, commitCount: nil, latestSubject: release.name ?? release.tagName)
    }

    public func install(_ update: AvailableUpdate, logFile: URL) async throws -> InstallOutcome {
        let release = try await latestRelease()
        guard release.tagName == update.identifier else {
            throw UpdateFailure("A newer release came out, check again")
        }
        guard let asset = release.assets.first(where: { $0.name.hasPrefix("\(appName)-") && $0.name.hasSuffix(".zip") }) else {
            throw UpdateFailure("The release has no \(appName) archive")
        }
        try? FileManager.default.removeItem(at: workDirectory)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        let (downloaded, response) = try await URLSession.shared.download(from: asset.browserDownloadURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateFailure("Couldn't download \(asset.name)")
        }
        let archive = workDirectory.appending(path: asset.name)
        try FileManager.default.moveItem(at: downloaded, to: archive)

        let extracted = workDirectory.appending(path: "extracted", directoryHint: .isDirectory)
        _ = try await runner.run(Self.ditto, ["-x", "-k", archive.path, extracted.path], in: workDirectory)
        let newApp = extracted.appending(path: "\(appName).app", directoryHint: .isDirectory)
        _ = try await runner.run(Self.codesign, ["--verify", "--deep", "--strict", newApp.path], in: workDirectory)
        let newRequirement = try await designatedRequirement(of: newApp)
        let currentRequirement = try await designatedRequirement(of: appURL)
        guard newRequirement == currentRequirement else {
            throw UpdateFailure("The downloaded app isn't signed like this one")
        }
        let replace = [
            "while kill -0 \(processIdentifier) 2>/dev/null; do sleep 0.2; done",
            "rm -rf \(ShellQuoting.quoted(appURL.path))",
            "ditto \(ShellQuoting.quoted(newApp.path)) \(ShellQuoting.quoted(appURL.path))",
            "open \(ShellQuoting.quoted(appURL.path))",
        ].joined(separator: "; ")
        let command = "nohup /bin/zsh -c \(ShellQuoting.quoted(replace)) >> \(ShellQuoting.quoted(logFile.path)) 2>&1 &"
        _ = try await runner.run(Self.shell, ["-c", command], in: workDirectory)
        return .needsQuit
    }

    private func latestRelease() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateFailure("GitHub returned no release")
        }
        return try Self.decode(data)
    }

    static func decode(_ data: Data) throws -> Release {
        guard let release = try? JSONDecoder().decode(Release.self, from: data) else {
            throw UpdateFailure("GitHub returned no release")
        }
        return release
    }

    private func designatedRequirement(of app: URL) async throws -> String {
        let output = try await runner.run(Self.codesign, ["-d", "-r-", app.path], in: workDirectory)
        guard let line = output.split(separator: "\n").first(where: { $0.contains("designated =>") }) else {
            throw UpdateFailure("Couldn't read the app's signature")
        }
        return String(line)
    }
}
