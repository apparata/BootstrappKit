import XCTest
@testable import BootstrappKit

final class BuildCheckTests: XCTestCase {

    private func parameter(_ id: String, default value: String = "", regex: String? = nil,
                           dependsOn: String? = nil) -> BootstrappParameter {
        BootstrappParameter(name: id, id: id, type: .string, validationRegex: regex.map { Regex($0) },
                            options: [], defaultStringValue: value, defaultBoolValue: false,
                            defaultOptionValue: 0, stringValue: value, dependsOnParameter: dependsOn)
    }

    private func flag(_ id: String, _ value: Bool) -> BootstrappParameter {
        BootstrappParameter(name: id, id: id, type: .bool, validationRegex: nil, options: [],
                            defaultStringValue: "", defaultBoolValue: value, defaultOptionValue: 0,
                            boolValue: value)
    }

    func testSampleValuesAreDistinctAndMatchTheFormat() throws {
        let filled = try TemplateBuildChecker.fillingSampleValues(in: [
            parameter("PACKAGE_NAME", regex: "^[A-Za-z0-9_]+$"),
            parameter("EXECUTABLE_NAME", regex: "^[A-Za-z0-9_]+$"),
            parameter("LIBRARY_NAME", regex: "^[A-Za-z0-9_]+$"),
            parameter("CUSTOM_URL_SCHEME", regex: "^[a-z]+$"),
            parameter("BUNDLE_ID_PREFIX", regex: "^[a-z]+\\.[a-z.]+$"),
        ])
        XCTAssertEqual(filled.map(\.stringValue),
                       ["CheckPackage", "CheckExecutable", "CheckLibrary", "checkcustomurlscheme", "com.example.checkbundleidprefix"])
    }

    func testValidValuesAreKept() throws {
        let filled = try TemplateBuildChecker.fillingSampleValues(in: [
            parameter("COPYRIGHT_HOLDER", default: "Apparata AB"),
            parameter("APP_NAME", regex: "^[A-Za-z]+$").withValue(value: "Given"),
            parameter("VERSION", default: "not a version", regex: "^[0-9.]+$"),
        ])
        XCTAssertEqual(filled.map(\.stringValue), ["Apparata AB", "Given", "1.0.0"])
    }

    func testUnusedParameterWithoutMatchIsLeftAlone() throws {
        let filled = try TemplateBuildChecker.fillingSampleValues(in: [
            flag("ENABLE_THING", false),
            parameter("THING", regex: "^#[0-9]{6}$", dependsOn: "ENABLE_THING"),
        ])
        XCTAssertEqual(filled[1].stringValue, "")

        XCTAssertThrowsError(try TemplateBuildChecker.fillingSampleValues(in: [
            flag("ENABLE_THING", true),
            parameter("THING", regex: "^#[0-9]{6}$", dependsOn: "ENABLE_THING"),
        ]))
    }

    func testFirstErrors() {
        let log = """
        CompileSwift normal arm64 /x/App.swift
        /x/App.swift:7:8: error: Unable to resolve module dependency: 'SettingsKit'
        /x/App.swift:7:8: error: Unable to resolve module dependency: 'SettingsKit'
        warning: something
        error: Multiple commands produce '/y/Info.plist'
        ** BUILD FAILED **
        """
        XCTAssertEqual(TemplateBuildChecker.firstErrors(in: log), [
            "/x/App.swift:7:8: error: Unable to resolve module dependency: 'SettingsKit'",
            "error: Multiple commands produce '/y/Info.plist'",
        ])
    }

    func testFirstErrorsWithColorCodes() {
        let log = """
        error: SwiftCompile normal arm64 failed with a nonzero exit code.
        /x/Lib.swift:8:28: \u{1B}[1;31merror: \u{1B}[1;39mcannot convert value of type 'String' to specified type 'Int'\u{1B}[0;0m
          \u{1B}[0;36m|\u{1B}[0;0m `- \u{1B}[1;31merror: \u{1B}[1;39mcannot convert value\u{1B}[0;0m
        error: Build failed
        """
        XCTAssertEqual(TemplateBuildChecker.firstErrors(in: log), [
            "/x/Lib.swift:8:28: error: cannot convert value of type 'String' to specified type 'Int'",
            "error: SwiftCompile normal arm64 failed with a nonzero exit code.",
            "error: Build failed",
        ])
    }

    func testFolderNameAndJSONData() {
        XCTAssertEqual(TemplateBuildChecker.folderName(for: "macOS Sidebar App (JSON Project)"),
                       "macOS Sidebar App -JSON Project-")
        XCTAssertEqual(TemplateBuildChecker.folderName(for: "a/b"), "a-b")
        let output = """
        --- xcodebuild: WARNING: Using the first of multiple matching destinations:
        { platform:macOS, arch:arm64, id:0000, name:My Mac }
        [
          { "target" : "App" }
        ]
        """
        let data = TemplateBuildChecker.jsonData(in: output)
        XCTAssertEqual(data.flatMap { String(data: $0, encoding: .utf8) }, "[\n  { \"target\" : \"App\" }\n]")
        XCTAssertNil(TemplateBuildChecker.jsonData(in: "error: no JSON here"))
    }
}
