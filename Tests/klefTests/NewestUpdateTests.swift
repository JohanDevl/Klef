import XCTest
@testable import klef

/// Which build Klef offers, from the JSON GitHub answers with.
final class NewestUpdateTests: XCTestCase {

    private let release = build("v0.5.0", "2027-01-10T12:00:00Z")
    private let nightly = build("nightly-20270112-0900", "2027-01-12T09:00:00Z")

    // MARK: - Stable

    func testStableOffersALaterRelease() throws {
        let update = try newest(.stable, json("v0.6.0", "2027-02-01T12:00:00Z"), after: release)
        XCTAssertEqual(update?.tag, "v0.6.0")
        XCTAssertEqual(update?.displayName, "0.6.0")
        XCTAssertNotNil(update?.installer)
    }

    func testTheRunningBuildIsNeverOfferedEvenIfGitHubDatesItLater() throws {
        XCTAssertNil(try newest(.stable, json("v0.5.0", "2027-01-10T12:05:00Z"), after: release))
    }

    func testLeavingNightlyWaitsForTheNextRelease() throws {
        XCTAssertNil(try newest(.stable, json("v0.5.0", "2027-01-10T12:00:00Z"), after: nightly))
        let next = try newest(.stable, json("v0.6.0", "2027-02-01T12:00:00Z"), after: nightly)
        XCTAssertEqual(next?.tag, "v0.6.0")
    }

    // MARK: - Nightly

    func testNightlyOffersTheLatestNightlyAndNothingElse() throws {
        let list = "[" + [
            json("v0.6.0", "2027-02-01T12:00:00Z"),
            json("nightly-20270113-0800", "2027-01-13T08:00:00Z", prerelease: true),
            json("nightly-20270114-0800", "2027-01-14T08:00:00Z", prerelease: true),
            json("v0.7.0-rc.1", "2027-02-02T12:00:00Z", prerelease: true),
        ].joined(separator: ",") + "]"

        XCTAssertEqual(try newest(.nightly, list, after: release)?.tag, "nightly-20270114-0800")
        XCTAssertEqual(try newest(.nightly, list, after: nightly)?.tag, "nightly-20270114-0800")
    }

    func testANightlyOlderThanTheRunningReleaseIsNotOffered() throws {
        let list = "[" + json("nightly-20270109-0800", "2027-01-09T08:00:00Z", prerelease: true) + "]"
        XCTAssertNil(try newest(.nightly, list, after: release))
    }

    // MARK: - Disk image

    func testAReleaseWithoutItsDiskImageYetIsNotOffered() throws {
        let pending = json("v0.6.0", "2027-02-01T12:00:00Z", assets: "")
        XCTAssertNil(try newest(.stable, pending, after: release))
    }

    func testADiskImageKlefCannotVerifyLeavesOnlyTheReleasePage() throws {
        let image = "https://github.com/JohanDevl/Klef/releases/download/v0.6.0/Klef-0.6.0.dmg"
        let elsewhere = "https://example.com/JohanDevl/Klef/releases/download/v0.6.0/Klef-0.6.0.dmg"
        let unverifiable = [
            asset(url: image, digest: nil),
            asset(url: image, digest: "sha256:1234"),
            asset(url: elsewhere, digest: digest),
            asset(url: image, digest: digest) + "," + asset(url: image, digest: digest),
        ]
        for assets in unverifiable {
            let update = try newest(
                .stable, json("v0.6.0", "2027-02-01T12:00:00Z", assets: assets), after: release
            )
            XCTAssertEqual(update?.tag, "v0.6.0", assets)
            XCTAssertNil(update?.installer, assets)
        }
    }
}

// MARK: - Fixtures

private let digest = "sha256:" + String(repeating: "ab", count: 32)

private func build(_ tag: String, _ date: String) -> ReleaseBuild {
    ReleaseBuild(tag: tag, committedAt: ISO8601DateFormatter().date(from: date)!)
}

private func newest(
    _ channel: UpdateChannel, _ response: String, after running: ReleaseBuild
) throws -> AvailableUpdate? {
    try UpdateChecker.newestUpdate(in: Data(response.utf8), on: channel, after: running)
}

private func asset(url: String, digest: String?) -> String {
    let digest = digest.map { "\"\($0)\"" } ?? "null"
    return """
    {"name":"Klef.dmg","size":1000,"browser_download_url":"\(url)","digest":\(digest)}
    """
}

private func json(
    _ tag: String, _ createdAt: String, prerelease: Bool = false, assets: String? = nil
) -> String {
    let url = "https://github.com/JohanDevl/Klef/releases/download/\(tag)/Klef.dmg"
    return """
    {"tag_name":"\(tag)","html_url":"https://github.com/JohanDevl/Klef/releases/tag/\(tag)",
     "prerelease":\(prerelease),"created_at":"\(createdAt)",
     "assets":[\(assets ?? asset(url: url, digest: digest))]}
    """
}
