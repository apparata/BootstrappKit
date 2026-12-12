import XCTest
@testable import BootstrappKit

final class PackageAdvisoryTests: XCTestCase {

    func testPackageNameFromRepositoryURL() throws {
        let cases = [
            "https://github.com/sparkle-project/Sparkle": "github.com/sparkle-project/Sparkle",
            "https://github.com/sparkle-project/Sparkle.git": "github.com/sparkle-project/Sparkle",
            "https://www.github.com/apple/swift-nio/": "github.com/apple/swift-nio",
            "HTTPS://GitHub.com/apparata/SystemKit.git/": "github.com/apparata/SystemKit"
        ]
        for (url, name) in cases {
            XCTAssertEqual(try PackageAdvisoryChecker.packageName(forRepositoryURL: url), name, url)
        }
        XCTAssertThrowsError(try PackageAdvisoryChecker.packageName(forRepositoryURL: "not a url"))
        XCTAssertThrowsError(try PackageAdvisoryChecker.packageName(forRepositoryURL: "https://github.com"))
    }

    func testParsesAdvisoryResponse() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
            .appendingPathComponent("Advisories/sparkle-2.9.1.json")
        let advisories = try PackageAdvisoryChecker.advisories(
            inResponse: try Data(contentsOf: url),
            packageName: "github.com/sparkle-project/Sparkle")

        XCTAssertEqual(advisories.map(\.identifier),
                       ["GHSA-g3hp-f6mg-559v", "GHSA-gmj2-gq3j-vqmj", "GHSA-hg88-v3cw-3qrh"])
        let delta = try XCTUnwrap(advisories.first { $0.identifier == "GHSA-hg88-v3cw-3qrh" })
        XCTAssertEqual(delta.severity, .medium)
        XCTAssertEqual(delta.vulnerableVersionRange, "<= 2.9.1")
        XCTAssertEqual(delta.firstPatchedVersion, "2.9.2")
        XCTAssertEqual(delta.url?.absoluteString, "https://github.com/advisories/GHSA-hg88-v3cw-3qrh")
        XCTAssertFalse(delta.summary.isEmpty)

        let unpatched = try XCTUnwrap(advisories.first { $0.identifier == "GHSA-g3hp-f6mg-559v" })
        XCTAssertNil(unpatched.firstPatchedVersion)
    }

    func testRejectsUnreadableResponse() {
        XCTAssertThrowsError(try PackageAdvisoryChecker.advisories(
            inResponse: Data("{\"message\": \"Not Found\"}".utf8), packageName: "github.com/a/b"))
    }

    func testSeverityOrder() {
        XCTAssertLessThan(PackageAdvisory.Severity.low, .medium)
        XCTAssertLessThan(PackageAdvisory.Severity.high, .critical)
        XCTAssertEqual([PackageAdvisory.Severity.medium, .critical, .low].max(), .critical)
    }

    /// Hits the network; skipped unless BOOTSTRAPPKIT_NETWORK_TESTS is set.
    func testLiveLookup() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BOOTSTRAPPKIT_NETWORK_TESTS"] != nil)
        let checker = PackageAdvisoryChecker()
        let old = BootstrappPackage(name: "Sparkle", url: "https://github.com/sparkle-project/Sparkle", version: "2.9.1")
        let new = BootstrappPackage(name: "Sparkle", url: "https://github.com/sparkle-project/Sparkle", version: "2.10.1")
        let checks = await checker.check([old, new])
        XCTAssertEqual(checks[0].advisories.count, 3)
        XCTAssertEqual(checks[1].advisories.count, 0)
        XCTAssertEqual(checks[0].highestSeverity, .medium)
    }
}
