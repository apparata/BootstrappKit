import XCTest
@testable import BootstrappKit

final class PackageUpdateTests: XCTestCase {

    // MARK: - Version checker

    func testRefsURL() throws {
        XCTAssertEqual(try PackageVersionChecker.refsURL(for: "https://github.com/apparata/CGMath.git").absoluteString,
                       "https://github.com/apparata/CGMath.git/info/refs?service=git-upload-pack")
        XCTAssertEqual(try PackageVersionChecker.refsURL(for: "https://github.com/sparkle-project/Sparkle/").absoluteString,
                       "https://github.com/sparkle-project/Sparkle.git/info/refs?service=git-upload-pack")
        XCTAssertThrowsError(try PackageVersionChecker.refsURL(for: "git@github.com:apparata/CGMath.git"))
    }

    func testVersionTagsFromRefsAdvertisement() {
        let advertisement = """
        001e# service=git-upload-pack
        0000015bfa330043161e8bef00a4b447077498fb3569792a HEAD\u{0}multi_ack thin-pack
        003ffa330043161e8bef00a4b447077498fb3569792a refs/heads/master
        003d8c75503f2a21b568b827fd8d1137c3b05a7803e9 refs/tags/1.0.0
        0040da6aac4e1b8b0c445d14378062e41f60eaf956df refs/tags/1.0.0^{}
        003d8c75503f2a21b568b827fd8d1137c3b05a7803e9 refs/tags/v1.23.0
        003d8c75503f2a21b568b827fd8d1137c3b05a7803e9 refs/tags/2.0.0-beta.1
        003d8c75503f2a21b568b827fd8d1137c3b05a7803e9 refs/tags/v1.5b6-carbon
        003d8c75503f2a21b568b827fd8d1137c3b05a7803e9 refs/tags/1.4
        0000
        """
        let tags = PackageVersionChecker.versionTags(inRefsAdvertisement: advertisement)
        XCTAssertEqual(Set(tags), ["1.0.0", "1.23.0", "1.4"])
        XCTAssertEqual(tags.max { PackageVersionChecker.isVersion($0, olderThan: $1) }, "1.23.0")
    }

    func testVersionComparison() {
        XCTAssertTrue(PackageVersionChecker.isVersion("1.9.0", olderThan: "1.10.0"))
        XCTAssertFalse(PackageVersionChecker.isVersion("1.0", olderThan: "1.0.0"))
        XCTAssertFalse(PackageVersionChecker.isVersion("1.0.0", olderThan: "1.0"))
    }

    func testStatus() {
        XCTAssertEqual(PackageVersionChecker.status(current: "1.8.0", latest: "1.8.1"), .minorOrPatch)
        XCTAssertEqual(PackageVersionChecker.status(current: "2.9.1", latest: "2.10.1"), .minorOrPatch)
        XCTAssertEqual(PackageVersionChecker.status(current: "1.2.0", latest: "2.1.2"), .major)
        XCTAssertEqual(PackageVersionChecker.status(current: "0.9.1", latest: "1.0.3"), .major)
        XCTAssertEqual(PackageVersionChecker.status(current: "0.1.1", latest: "0.2.1"), .major)
        XCTAssertEqual(PackageVersionChecker.status(current: "0.2.1", latest: "0.2.3"), .minorOrPatch)
        XCTAssertEqual(PackageVersionChecker.status(current: "1.0.0", latest: "1.0"), .upToDate)
        XCTAssertEqual(PackageVersionChecker.status(current: "2.0.0", latest: "1.9.0"), .upToDate)
        guard case .unknown = PackageVersionChecker.status(current: "main", latest: "1.0.0") else {
            return XCTFail("Expected .unknown for a branch name")
        }
    }

    // MARK: - Specification writer

    /// Tabs and a trailing comma, like the real templates.
    private let specification = """
    {
    \t"specificationVersion": "1.0.0",
    \t"id": "Test",
    \t"type": "General",
    \t"description": "A \\"quoted\\" description with a { brace and \\"version\\": \\"9.9.9\\".",
    \t"outputDirectoryName": "Out",
    \t"parameters": [
    \t\t{
    \t\t\t"name": "Sparkle",
    \t\t\t"id": "SPARKLE",
    \t\t\t"type": "String",
    \t\t},
    \t],
    \t"packages": [
    \t\t{
    \t\t\t"name": "Sparkle",
    \t\t\t"url": "https://github.com/sparkle-project/Sparkle",
    \t\t\t"version": "2.9.1"
    \t\t},
    \t\t{
    \t\t\t"name": "SystemKit",
    \t\t\t"version": "1.8.0",
    \t\t\t"url": "https://github.com/apparata/SystemKit.git"
    \t\t}
    \t]
    }
    """

    func testWriterOnlyChangesVersionValues() throws {
        let updated = try SpecificationPackageVersionWriter()
            .updatingVersions(["Sparkle": "2.10.1", "SystemKit": "1.8.1"], in: specification)
        let expected = specification
            .replacingOccurrences(of: "\"version\": \"2.9.1\"", with: "\"version\": \"2.10.1\"")
            .replacingOccurrences(of: "\"version\": \"1.8.0\"", with: "\"version\": \"1.8.1\"")
        XCTAssertEqual(updated, expected)
    }

    func testWriterUpdatesOnlySelectedPackages() throws {
        let updated = try SpecificationPackageVersionWriter()
            .updatingVersions(["SystemKit": "1.8.1"], in: specification)
        XCTAssertTrue(updated.contains("\"version\": \"2.9.1\""))
        XCTAssertTrue(updated.contains("\"version\": \"1.8.1\""))
    }

    func testWriterRejectsUnknownPackage() {
        XCTAssertThrowsError(try SpecificationPackageVersionWriter()
            .updatingVersions(["Nope": "1.0.0"], in: specification))
    }

    func testWriterRejectsInvalidVersion() {
        XCTAssertThrowsError(try SpecificationPackageVersionWriter()
            .updatingVersions(["Sparkle": "2.10\"1"], in: specification))
    }

    func testWriterWritesFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Bootstrapp-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try specification.write(to: url, atomically: true, encoding: .utf8)
        try SpecificationPackageVersionWriter().updateVersions(["Sparkle": "2.10.1"], inSpecificationAt: url)
        let decoded = try JSONDecoder().decode(BootstrappSpecification.self, from: Data(contentsOf: url))
        XCTAssertEqual(decoded.packages.map(\.version), ["2.10.1", "1.8.0"])
    }
}
