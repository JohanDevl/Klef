import Foundation

/// Which builds the user wants to be offered.
enum UpdateChannel: String, CaseIterable {
    /// Releases cut from `main` when the version changes.
    case stable
    /// Pre-releases built from every push to `develop`.
    case nightly
}

/// A build published by the release workflows, identified by its tag.
///
/// The marketing version can't play that role: every nightly carries the
/// version of the release before it. The tag says *which* build this is, and
/// the date of its commit says where it stands among the others, across both
/// channels.
struct ReleaseBuild: Equatable {

    /// How `nightly.yml` starts its tags. Stable tags are `v1.2.3`.
    static let nightlyTagPrefix = "nightly-"

    /// `v0.5.0` or `nightly-20261230-1321`.
    let tag: String
    let committedAt: Date

    /// Reads what `bundle-app.sh` stamped into the bundle's Info.plist.
    ///
    /// `nil` for anything the workflows didn't publish: a local bundle, or a
    /// bare binary out of `.build/`. Such a build has no place among the
    /// published ones, so it is never updated.
    init?(bundle: Bundle) {
        guard
            let tag = bundle.infoDictionary?["KlefBuildTag"] as? String,
            let rawDate = bundle.infoDictionary?["KlefBuildDate"] as? String,
            let date = ISO8601DateFormatter().date(from: rawDate)
        else {
            return nil
        }
        self.init(tag: tag, committedAt: date)
    }

    init(tag: String, committedAt: Date) {
        self.tag = tag
        self.committedAt = committedAt
    }

    /// The running build.
    static let current = ReleaseBuild(bundle: .main)

    var channel: UpdateChannel {
        tag.hasPrefix(Self.nightlyTagPrefix) ? .nightly : .stable
    }

    var displayName: String { Self.displayName(for: tag) }

    /// `0.5.0` for `v0.5.0`; a nightly goes by its tag.
    static func displayName(for tag: String) -> String {
        tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }
}
