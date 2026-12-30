import Foundation

/// A published build that is newer than the running one.
struct AvailableUpdate: Equatable {
    let tag: String
    let releaseURL: URL

    /// The release's disk image, when Klef can install it in place. `nil`
    /// leaves the release page as the only route — see `InstallerAsset`.
    let installer: InstallerAsset?

    var displayName: String { ReleaseBuild.displayName(for: tag) }
}

/// A release's disk image, and what the download has to match before
/// `UpdateInstaller` will touch it.
struct InstallerAsset: Equatable {
    let downloadURL: URL
    let size: Int
    /// Lowercase hex. GitHub computes it when the asset is uploaded.
    let sha256: String
}

/// Asks the GitHub Releases API whether a newer build has been published on
/// the user's channel.
///
/// Deliberately *only* a notifier: it reports what exists and never acts on
/// it. Installing is a separate step — `UpdateInstaller`, run when the user
/// clicks Install Update — for a reason specific to Klef: builds are ad-hoc
/// signed, so the binary's CDHash changes on every release, and macOS keys the
/// Input Monitoring grant to that hash. Any update revokes the permission Klef
/// needs to do its one job. One landed silently in the background would leave
/// the user with an app that looks fine and does nothing; one they asked for
/// can walk them straight to the re-grant that must follow it.
///
/// Revisit once releases are Developer ID signed: a stable signing identity
/// means TCC survives updates, and background updates become reasonable.
enum UpdateChecker {

    // MARK: - Configuration

    static let repository = "JohanDevl/Klef"

    /// `/releases/latest` skips pre-releases, which is what nightlies are. They
    /// would push the last stable release far down the list, so each channel
    /// asks for its own.
    private static func endpoint(for channel: UpdateChannel) -> URL {
        let query: String
        switch channel {
        case .stable: query = "releases/latest"
        case .nightly: query = "releases?per_page=30"
        }
        return URL(string: "https://api.github.com/repos/\(repository)/\(query)")!
    }

    /// Often enough to follow nightlies, and four requests a day is nothing to
    /// the unauthenticated GitHub API, which allows sixty an hour per IP.
    private static let checkInterval: TimeInterval = 6 * 60 * 60

    /// Sent with every request Klef makes; GitHub rejects API calls without
    /// one. Carries the version and nothing else.
    static var userAgent: String {
        "Klef/\(AppVersion.current?.description ?? "dev")"
    }

    private static let enabledKey = "klef.updateCheck.enabled"
    private static let channelKey = "klef.updateCheck.channel"
    private static let lastCheckKey = "klef.updateCheck.lastCheckAt"

    // MARK: - Errors

    enum CheckError: LocalizedError {
        case notPublished
        case rateLimited
        case http(Int)
        case malformedResponse

        var errorDescription: String? {
            switch self {
            case .notPublished:
                return "This copy of Klef was built from source: it doesn't update itself."
            case .rateLimited:
                return "GitHub rate limit reached. Try again later."
            case .http(let code):
                return "GitHub returned HTTP \(code)."
            case .malformedResponse:
                return "Couldn't read GitHub's response."
            }
        }
    }

    // MARK: - Preferences

    /// Opt-out switch. Defaults to enabled; `UserDefaults` returns `false` for
    /// an absent bool, so first-run absence is registered explicitly rather
    /// than read directly.
    static var isEnabled: Bool {
        get {
            UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
        }
    }

    /// Until the user picks one, the channel of the running build: whoever
    /// installs a nightly by hand wants the next one, not the next release.
    static var channel: UpdateChannel {
        get {
            UserDefaults.standard.string(forKey: channelKey).flatMap(UpdateChannel.init)
                ?? ReleaseBuild.current?.channel
                ?? .stable
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: channelKey)
        }
    }

    static var lastCheckedAt: Date? {
        UserDefaults.standard.object(forKey: lastCheckKey) as? Date
    }

    // MARK: - Checking

    /// Runs a check only if enabled and the interval has elapsed. Used on
    /// launch and by the hourly timer; silently does nothing otherwise.
    static func checkIfDue(completion: @escaping (Result<AvailableUpdate?, Error>) -> Void) {
        guard isEnabled, ReleaseBuild.current != nil else { return }
        if let last = lastCheckedAt, Date().timeIntervalSince(last) < checkInterval {
            return
        }
        check(completion: completion)
    }

    /// Runs a check unconditionally. Used by the "Check for Updates" commands.
    /// The completion is always delivered on the main queue.
    ///
    /// A `nil` success value means "checked, nothing newer" — distinct from a
    /// failure, so the UI can tell "you're up to date" from "the check broke".
    static func check(completion: @escaping (Result<AvailableUpdate?, Error>) -> Void) {
        guard let current = ReleaseBuild.current else {
            deliver(.failure(CheckError.notPublished), to: completion)
            return
        }

        let channel = Self.channel
        var request = URLRequest(url: endpoint(for: channel))
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        // The whole point is freshness; a cached 200 would hide a new release.
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                deliver(.failure(error), to: completion)
                return
            }

            // Only once GitHub has answered: at login the network is often not
            // up yet, and that must not cost the next six hours of checks.
            UserDefaults.standard.set(Date(), forKey: lastCheckKey)

            guard let http = response as? HTTPURLResponse else {
                deliver(.failure(CheckError.malformedResponse), to: completion)
                return
            }

            switch http.statusCode {
            case 200:
                break
            case 404:
                // The repository has no published releases yet. Not an error
                // worth showing anyone — there is simply nothing newer.
                deliver(.success(nil), to: completion)
                return
            case 403, 429:
                deliver(.failure(CheckError.rateLimited), to: completion)
                return
            default:
                deliver(.failure(CheckError.http(http.statusCode)), to: completion)
                return
            }

            do {
                let update = try newestUpdate(in: data ?? Data(), on: channel, after: current)
                let outcome = update.map { "\($0.displayName) available" } ?? "nothing newer"
                Log.info("update check (\(channel.rawValue)): \(outcome), running \(current.displayName)")
                deliver(.success(update), to: completion)
            } catch {
                deliver(.failure(CheckError.malformedResponse), to: completion)
            }
        }
        task.resume()
    }

    /// Picks the build to offer out of GitHub's answer for `channel`.
    ///
    /// Newer means a later commit, whichever channel the running build came
    /// from, so switching channels never goes backwards: from a nightly, Stable
    /// resumes with the next release. `created_at` is the date of the tagged
    /// commit, but GitHub has been seen to give a release a later one, hence
    /// the tag check — without it the running build could be offered forever.
    static func newestUpdate(
        in response: Data,
        on channel: UpdateChannel,
        after running: ReleaseBuild
    ) throws -> AvailableUpdate? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let releases: [Release]
        switch channel {
        case .stable:
            releases = [try decoder.decode(Release.self, from: response)]
        case .nightly:
            releases = try decoder.decode([Release].self, from: response)
                .filter { $0.prerelease && $0.tagName.hasPrefix(ReleaseBuild.nightlyTagPrefix) }
        }

        return releases
            .filter { $0.tagName != running.tag && $0.createdAt > running.committedAt }
            // release-please publishes a release about a minute before its disk
            // image is attached. Until then there is nothing to install.
            .filter { !$0.diskImages.isEmpty }
            .max { $0.createdAt < $1.createdAt }
            .map { release in
                AvailableUpdate(
                    tag: release.tagName,
                    releaseURL: release.htmlURL,
                    installer: installerAsset(in: release)
                )
            }
    }

    // MARK: - Session

    /// Ephemeral rather than `URLSession.shared`: no cookie store, no credential
    /// store, no on-disk cache. The README promises Klef's requests carry
    /// nothing beyond the IP and User-Agent, and this is what makes that
    /// literally true rather than merely true in practice. Shared with
    /// `UpdateInstaller` so the download keeps the same promise.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    // MARK: - Private helpers

    /// The disk image Klef is willing to install, or `nil`.
    ///
    /// Strict on purpose, because whatever this returns gets downloaded and
    /// swapped in for the running app: exactly one `.dmg`, served from this
    /// repository's own release downloads over HTTPS, with a SHA-256 digest to
    /// hold the download to. Anything less falls back to the release page.
    private static func installerAsset(in release: Release) -> InstallerAsset? {
        let digestPrefix = "sha256:"
        guard
            release.diskImages.count == 1,
            let image = release.diskImages.first,
            let size = image.size,
            let digest = image.digest,
            digest.hasPrefix(digestPrefix),
            let url = image.browserDownloadURL.flatMap(URL.init(string:)),
            url.scheme == "https",
            url.host == "github.com",
            url.path.hasPrefix("/\(repository)/releases/download/")
        else {
            return nil
        }

        let hex = digest.dropFirst(digestPrefix.count).lowercased()
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }

        return InstallerAsset(downloadURL: url, size: size, sha256: hex)
    }

    private static func deliver(
        _ result: Result<AvailableUpdate?, Error>,
        to completion: @escaping (Result<AvailableUpdate?, Error>) -> Void
    ) {
        DispatchQueue.main.async { completion(result) }
    }

    /// Only the fields Klef uses; every other key in the payload is ignored.
    private struct Release: Decodable {
        let tagName: String
        let htmlURL: URL
        let prerelease: Bool
        let createdAt: Date
        let assets: [Asset]

        var diskImages: [Asset] {
            assets.filter { $0.name?.hasSuffix(".dmg") == true }
        }

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case prerelease
            case createdAt = "created_at"
            case assets
        }

        /// An asset with odd or missing details must not cost the user the
        /// notification itself, so assets decode leniently and
        /// `installerAsset` does the judging.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            tagName = try container.decode(String.self, forKey: .tagName)
            htmlURL = try container.decode(URL.self, forKey: .htmlURL)
            prerelease = try container.decode(Bool.self, forKey: .prerelease)
            createdAt = try container.decode(Date.self, forKey: .createdAt)
            assets = (try? container.decode([Asset].self, forKey: .assets)) ?? []
        }

        struct Asset: Decodable {
            let name: String?
            let size: Int?
            let browserDownloadURL: String?
            /// `sha256:<hex>`. Absent on assets uploaded before GitHub started
            /// computing digests.
            let digest: String?

            enum CodingKeys: String, CodingKey {
                case name
                case size
                case browserDownloadURL = "browser_download_url"
                case digest
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                name = try? container.decode(String.self, forKey: .name)
                size = try? container.decode(Int.self, forKey: .size)
                browserDownloadURL = try? container.decode(String.self, forKey: .browserDownloadURL)
                digest = try? container.decode(String.self, forKey: .digest)
            }
        }
    }
}
