import XCTest
@testable import BootstrappKit

final class BootstrappKitTests: XCTestCase {

    // MARK: - Specification decoding

    private func decodeSpecification(_ extraFields: String) throws -> BootstrappSpecification {
        let json = """
        {
            "specificationVersion": "1.0.0",
            "id": "Test",
            "type": "Xcode Project",
            "description": "Test",
            "projectSpecification": "XcodeProject.yml",
            "outputDirectoryName": "Out"\(extraFields)
        }
        """
        return try JSONDecoder().decode(BootstrappSpecification.self, from: Data(json.utf8))
    }

    func testParameterSuggestions() throws {
        let specification = try decodeSpecification("""
            , "parameters": [
                { "name": "Team", "id": "TEAM", "type": "String", "default": "AAA",
                  "suggestions": [{ "value": "AAA", "name": "First Team" }, "BBB"] },
                { "name": "Plain", "id": "PLAIN", "type": "String" }
            ]
            """)
        let team = try XCTUnwrap(specification.parameters.first)
        XCTAssertEqual(team.suggestions, [ParameterSuggestion(value: "AAA", name: "First Team"),
                                          ParameterSuggestion(value: "BBB")])
        XCTAssertEqual(team.suggestions.map(\.label), ["First Team (AAA)", "BBB"])
        XCTAssertEqual(team.withValue(value: "BBB").suggestions, team.suggestions)
        XCTAssertEqual(specification.parameters.last?.suggestions, [])

        // Encoding keeps the suggestions (and the validation regex under its own key).
        let encoded = try JSONEncoder().encode(team)
        let decoded = try JSONDecoder().decode(BootstrappParameter.self, from: encoded)
        XCTAssertEqual(decoded.suggestions, team.suggestions)
        XCTAssertEqual(decoded.id, "TEAM")
    }

    func testEncodedValidationRegexKeepsTheID() throws {
        let json = #"{ "name": "N", "id": "NAME", "type": "String", "validationRegex": "^[A-Z]+$" }"#
        let parameter = try JSONDecoder().decode(BootstrappParameter.self, from: Data(json.utf8))
        let decoded = try JSONDecoder().decode(BootstrappParameter.self, from: JSONEncoder().encode(parameter))
        XCTAssertEqual(decoded.id, "NAME")
        XCTAssertEqual(decoded.validationRegex?.pattern, "^[A-Z]+$")
    }

    func testProjectFormatDefaultsToXcodeGen() throws {
        let specification = try decodeSpecification("")
        XCTAssertEqual(specification.projectFormat, .xcodeGen)
    }

    func testProjectFormatJSON() throws {
        let specification = try decodeSpecification(#", "projectFormat": "JSON""#)
        XCTAssertEqual(specification.projectFormat, .json)
    }

    func testUnknownProjectFormatThrows() {
        XCTAssertThrowsError(try decodeSpecification(#", "projectFormat": "Bazel""#))
    }

    func testTemplateVersionIsDecodedFromItsOwnKey() throws {
        let specification = try decodeSpecification(#", "templateVersion": "2.3.4""#)
        XCTAssertEqual(specification.specificationVersion.string, "1.0.0")
        XCTAssertEqual(specification.templateVersion.string, "2.3.4")
    }

    func testTemplateVersionFallsBackToSpecificationVersion() throws {
        let specification = try decodeSpecification("")
        XCTAssertEqual(specification.templateVersion.string, "1.0.0")
    }

    func testSpecificationRoundTripsProjectFormat() throws {
        let specification = try decodeSpecification(#", "projectFormat": "JSON", "templateVersion": "2.0.0""#)
        let data = try JSONEncoder().encode(specification)
        let decoded = try JSONDecoder().decode(BootstrappSpecification.self, from: data)
        XCTAssertEqual(decoded.projectFormat, .json)
        XCTAssertEqual(decoded.templateVersion.string, "2.0.0")
    }

    // MARK: - JSON project format instantiation

    func testInstantiateJSONProjectTemplate() throws {
        let fixtureURL = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
            .appendingPathComponent("JSONProject")
        let specificationData = try Data(contentsOf: fixtureURL.appendingPathComponent("Bootstrapp.json"))
        let specification = try JSONDecoder().decode(BootstrappSpecification.self, from: specificationData)
        XCTAssertEqual(specification.projectFormat, .json)

        let template = BootstrappTemplate(id: specification.id,
                                          url: fixtureURL,
                                          specification: specification,
                                          document: nil,
                                          previewImageFiles: [],
                                          presetsPath: nil)

        let appName = "JSONFixtureApp\(UUID().uuidString.prefix(8))"
        let parameters = specification.parameters.map { $0.withValue(value: appName) }
        let packages = specification.packages + [
            BootstrappPackage(name: "SystemKit", url: "https://github.com/apparata/SystemKit.git", version: "1.8.0")
        ]

        let bootstrapp = Bootstrapp(template: template, parameters: parameters, packages: packages)
        let projectPath = try bootstrapp.instantiateTemplate()
        defer { try? projectPath.deletingLastComponent.remove() }

        XCTAssertEqual(projectPath.lastComponent, "\(appName).xcodeproj")

        let projectFile = projectPath.appendingComponent("project.xcproj")
        let data = try Data(contentsOf: projectFile.url)
        let object = try JSONSerialization.jsonObject(with: data, options: [.json5Allowed])
        let project = try XCTUnwrap(object as? [String: Any])

        let targets = try XCTUnwrap(project["targets"] as? [[String: Any]])
        XCTAssertEqual(targets.first?["name"] as? String, appName)

        let repositories = (project["packages"] as? [[String: Any]])?.compactMap { $0["repository"] as? String }
        XCTAssertEqual(repositories, [
            "https://github.com/apparata/CGMath.git",
            "https://github.com/apparata/SystemKit.git"
        ])

        let headerTemplate = projectPath.appendingComponent("xcshareddata/IDETemplateMacros.plist")
        XCTAssertTrue(FileManager.default.fileExists(atPath: headerTemplate.string))

        let sourceFile = projectPath.deletingLastComponent.appendingComponent("\(appName)/App.swift")
        XCTAssertEqual(try String(contentsOf: sourceFile.url, encoding: .utf8), "// \(appName)\n")
    }

    // MARK: - Output directory

    private func makeFixtureBootstrapp(appName: String, outputDirectory: Path?) throws -> Bootstrapp {
        let fixtureURL = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
            .appendingPathComponent("JSONProject")
        let specificationData = try Data(contentsOf: fixtureURL.appendingPathComponent("Bootstrapp.json"))
        let specification = try JSONDecoder().decode(BootstrappSpecification.self, from: specificationData)
        let template = BootstrappTemplate(id: specification.id,
                                          url: fixtureURL,
                                          specification: specification,
                                          document: nil,
                                          previewImageFiles: [],
                                          presetsPath: nil)
        return Bootstrapp(template: template,
                          parameters: specification.parameters.map { $0.withValue(value: appName) },
                          packages: specification.packages,
                          outputDirectory: outputDirectory)
    }

    // MARK: - XcodeGen synced folders

    /// Excludes and Info.plist files in a synced folder must become membership exceptions,
    /// also when the output directory is spelled with a leading /private.
    func testSyncedFolderExceptionsUnderPrivatePath() throws {
        let fixtureURL = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
            .appendingPathComponent("SyncedFolderProject")
        let specificationData = try Data(contentsOf: fixtureURL.appendingPathComponent("Bootstrapp.json"))
        let specification = try JSONDecoder().decode(BootstrappSpecification.self, from: specificationData)
        let template = BootstrappTemplate(id: specification.id,
                                          url: fixtureURL,
                                          specification: specification,
                                          document: nil,
                                          previewImageFiles: [],
                                          presetsPath: nil)

        let temporary = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
        let privateTemporary = temporary.hasPrefix("/private/") ? temporary : "/private" + temporary
        try XCTSkipUnless(FileManager.default.fileExists(atPath: privateTemporary),
                          "No /private form of the temporary directory on this system.")
        let outputDirectory = Path(privateTemporary).appendingComponent("SyncedDir-\(UUID().uuidString)")
        defer { try? outputDirectory.remove() }

        let bootstrapp = Bootstrapp(template: template,
                                    parameters: specification.parameters.map { $0.withValue(value: "SyncedApp") },
                                    packages: [],
                                    outputDirectory: outputDirectory)
        let projectPath = try bootstrapp.instantiateTemplate()

        let pbxproj = try String(contentsOf: projectPath.appendingComponent("project.pbxproj").url, encoding: .utf8)
        XCTAssertTrue(pbxproj.contains("PBXFileSystemSynchronizedRootGroup"))
        XCTAssertTrue(pbxproj.contains("isa = PBXFileSystemSynchronizedBuildFileExceptionSet"))
        XCTAssertTrue(pbxproj.contains("iOS/Info.plist,"), "The excluded file is not a membership exception.")
        XCTAssertTrue(pbxproj.contains("macOS/Info.plist,"), "The INFOPLIST_FILE is not a membership exception.")
    }

    func testInstantiateIntoOutputDirectory() throws {
        let outputDirectory = Path(NSTemporaryDirectory()).appendingComponent("OutputDir-\(UUID().uuidString)")
        defer { try? outputDirectory.remove() }

        let projectPath = try makeFixtureBootstrapp(appName: "OutApp", outputDirectory: outputDirectory)
            .instantiateTemplate()

        XCTAssertEqual(projectPath.string, outputDirectory.appendingComponent("OutApp/OutApp.xcodeproj").string)
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectPath.appendingComponent("project.xcproj").string))
    }

    func testOutputDirectoryNeverOverwritesExistingProject() throws {
        let outputDirectory = Path(NSTemporaryDirectory()).appendingComponent("OutputDir-\(UUID().uuidString)")
        defer { try? outputDirectory.remove() }
        let existing = outputDirectory.appendingComponent("OutApp")
        try existing.createDirectory()
        let keepFile = existing.appendingComponent("keep.txt")
        try "keep".write(to: keepFile.url, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try makeFixtureBootstrapp(appName: "OutApp", outputDirectory: outputDirectory)
            .instantiateTemplate()) { error in
            guard case Bootstrapp.Error.outputPathAlreadyExists = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: keepFile.string))
    }

    func testFinalizerRejectsMissingProjectFile() throws {
        let directory = Path(NSTemporaryDirectory()).appendingComponent("Missing-\(UUID().uuidString).xcodeproj")
        try directory.createDirectory()
        defer { try? directory.remove() }
        XCTAssertThrowsError(try JSONXcodeProjectFinalizer().finalize(xcodeProjectPath: directory, context: [:]))
    }

    func testFinalizerRejectsInvalidProjectFile() throws {
        let directory = Path(NSTemporaryDirectory()).appendingComponent("Invalid-\(UUID().uuidString).xcodeproj")
        try directory.createDirectory()
        defer { try? directory.remove() }
        try "{ \"targets\": [ ".write(to: directory.appendingComponent("project.xcproj").url,
                                       atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try JSONXcodeProjectFinalizer().finalize(xcodeProjectPath: directory, context: [:]))
    }
}
