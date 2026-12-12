import XCTest
@testable import BootstrappKit

final class PreviewAndValidationTests: XCTestCase {

    private func loadFixture(_ name: String) throws -> BootstrappTemplate {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
            .appendingPathComponent(name)
        let data = try Data(contentsOf: url.appendingPathComponent("Bootstrapp.json"))
        let specification = try JSONDecoder().decode(BootstrappSpecification.self, from: data)
        return BootstrappTemplate(id: specification.id, url: url, specification: specification,
                                  document: nil, previewImageFiles: [], presetsPath: nil)
    }

    // MARK: - Preview

    func testPreviewRendersNamesAndContentWithoutWriting() throws {
        let template = try loadFixture("JSONProject")
        let parameters = template.specification.parameters.map { $0.withValue(value: "PreviewApp") }
        let bootstrapp = Bootstrapp(template: template, parameters: parameters,
                                    packages: template.specification.packages)

        let preview = try bootstrapp.preview()
        XCTAssertEqual(preview.outputDirectoryName, "PreviewApp")
        let entry = try XCTUnwrap(preview.entries.first { $0.sourcePath == "<{APP_NAME}>/App.swift" })
        XCTAssertEqual(entry.renderedPath, "PreviewApp/App.swift")
        XCTAssertTrue(entry.isIncluded)
        XCTAssertTrue(entry.isParametrized)
        XCTAssertFalse(entry.isDirectory)

        XCTAssertEqual(try bootstrapp.previewContent(ofSourcePath: entry.sourcePath), .text("// PreviewApp\n"))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: Path.temporaryDirectory.appendingComponent("Results").appendingComponent("PreviewApp").string))
    }

    func testPreviewMarksExcludedEntries() throws {
        let template = try loadFixture("Broken")
        let parameters = template.specification.parameters.map { parameter in
            parameter.id == "EXTRA" ? parameter.withValue(value: false) : parameter.withValue(value: "N")
        }
        let preview = try Bootstrapp(template: template, parameters: parameters, packages: []).preview()
        let directory = try XCTUnwrap(preview.entries.first { $0.sourcePath == "Optional" })
        let file = try XCTUnwrap(preview.entries.first { $0.sourcePath == "Optional/Extra.swift" })
        XCTAssertEqual(directory.exclusionReason, "if: EXTRA")
        XCTAssertEqual(file.exclusionReason, "if: EXTRA")
        XCTAssertFalse(preview.entries.contains { $0.sourcePath.hasSuffix(".DS_Store") })
    }

    // MARK: - Validation

    func testValidatorFindsEachMistake() throws {
        let issues = BootstrappTemplateValidator(template: try loadFixture("Broken")).validate()
        func has(_ severity: BootstrappTemplateIssue.Severity, _ file: String, line: Int? = nil, _ text: String) -> Bool {
            issues.contains { $0.severity == severity && $0.file == file && $0.message.contains(text)
                && (line == nil || $0.line == line) }
        }
        let main = "<{NAME}>/Main.swift"
        XCTAssertTrue(has(.error, "Bootstrapp.json", "depends on \"MISSING\""), "\(issues)")
        XCTAssertTrue(has(.error, "Bootstrapp.json", "\"<{GIT}>git\", which doesn't exist"), "\(issues)")
        XCTAssertTrue(has(.error, main, line: 2, "\"items\" isn't a parameter"), "\(issues)")
        XCTAssertTrue(has(.error, main, line: 3, "This \"if\" has no \"end\""), "\(issues)")
        XCTAssertTrue(has(.warning, main, line: 5, "Unknown transformer \"#shouted\""), "\(issues)")
        XCTAssertTrue(has(.warning, "README.md", line: 1, "doesn't match parametrizableFiles"), "\(issues)")
        XCTAssertTrue(has(.warning, "Bootstrapp.json", "\"UNUSED\" isn't used"), "\(issues)")
        XCTAssertTrue(has(.warning, "Bootstrapp.json", "suggests \"BAD\", which doesn't match"), "\(issues)")
        XCTAssertTrue(has(.warning, "Bootstrapp.json", "suggests \"ok\" more than once"), "\(issues)")
        XCTAssertTrue(has(.warning, "Bootstrapp.json", "\"FLAG\" has suggestions, but only String"), "\(issues)")
        // The loop variable is not a mistake, and used parameters aren't reported.
        XCTAssertFalse(issues.contains { $0.message.contains("\"item.name\"") }, "\(issues)")
        XCTAssertFalse(issues.contains { $0.message.contains("\"NAME\" isn't used") }, "\(issues)")
        // Errors come first.
        XCTAssertEqual(issues.first?.severity, .error)
    }

    func testValidTemplateHasNoIssues() throws {
        XCTAssertEqual(BootstrappTemplateValidator(template: try loadFixture("JSONProject")).validate(), [])
    }
}
