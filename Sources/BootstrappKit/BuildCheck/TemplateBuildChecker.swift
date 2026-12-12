//
//  Copyright © 2026 Apparata AB. All rights reserved.
//

import Foundation

// MARK: - Result

/// The result of generating a project from a template and building it.
public struct TemplateBuildCheck: Sendable, Hashable, Codable {

    /// One build of the generated project, for one platform.
    public struct Build: Sendable, Hashable, Codable {
        /// A readable platform name, e.g. "macOS", "iOS", or "Swift package".
        public let platform: String
        /// The command's arguments after `xcrun`, for reproducing the build.
        public let command: [String]
        public let succeeded: Bool
        /// The first distinct error lines of the build log.
        public let errors: [String]
        /// The full build log.
        public let logPath: String

        public init(platform: String, command: [String], succeeded: Bool, errors: [String], logPath: String) {
            self.platform = platform
            self.command = command
            self.succeeded = succeeded
            self.errors = errors
            self.logPath = logPath
        }
    }

    public let templateID: String
    public let date: Date
    public let duration: TimeInterval
    /// The parameter values the project was generated with, as text.
    public let parameterValues: [String: String]
    /// Why nothing was built for a template type that has nothing to build.
    public let skippedReason: String?
    /// A failure before any build could run: generating the project, or finding its schemes.
    public let failure: String?
    public let builds: [Build]
    /// Where the generated project was written, if it was kept.
    public let outputPath: String?

    public var isSkipped: Bool { skippedReason != nil }

    public var succeeded: Bool {
        skippedReason == nil && failure == nil && !builds.isEmpty && builds.allSatisfy(\.succeeded)
    }

    public var failed: Bool { skippedReason == nil && !succeeded }

    public init(templateID: String, date: Date, duration: TimeInterval, parameterValues: [String: String],
                skippedReason: String?, failure: String?, builds: [Build], outputPath: String?) {
        self.templateID = templateID
        self.date = date
        self.duration = duration
        self.parameterValues = parameterValues
        self.skippedReason = skippedReason
        self.failure = failure
        self.builds = builds
        self.outputPath = outputPath
    }
}

// MARK: - Checker

/// Generates a project from a template, with sample values for its parameters, and builds it:
/// `swift build` for Swift packages, `xcodebuild` for every platform an Xcode project supports.
/// This catches what validation can't, like a package the code imports but the template doesn't
/// list, or a project that copies the same file twice.
///
/// Builds run one at a time and take minutes. Generating changes the process's current directory
/// for XcodeGen templates, so don't run two checks at once. Cancelling the task stops the build.
public struct TemplateBuildChecker {

    public enum Stage: Sendable, Hashable {
        case generating
        case findingSchemes
        case building(platform: String)
    }

    /// The folder the checks work in. Each template gets a subfolder with its generated project,
    /// derived data and build logs.
    public let workingDirectory: Path

    /// Whether to keep the generated project and its derived data after the check. Logs are
    /// always kept.
    public let keepsOutput: Bool

    public init(workingDirectory: Path, keepsOutput: Bool = false) {
        self.workingDirectory = workingDirectory
        self.keepsOutput = keepsOutput
    }

    /// Whether the checker builds projects of this kind of template.
    public static func isBuildable(_ specification: BootstrappSpecification) -> Bool {
        switch specification.type {
        case .swiftPackage, .xcodeProject: return true
        case .general, .generalMetaTemplate, .swiftMetaTemplate, .xcodeMetaTemplate: return false
        }
    }

    /// Generates a project from the template and builds it.
    ///
    /// - Parameters:
    ///   - parameters: The parameters with values. When `nil`, ``sampleParameters(for:)``.
    ///   - packages: The packages to add. When `nil`, the specification's.
    ///   - progress: Called as the check moves on to each stage.
    public func check(_ template: BootstrappTemplate,
                      parameters: [BootstrappParameter]? = nil,
                      packages: [BootstrappPackage]? = nil,
                      progress: (@Sendable (Stage) -> Void)? = nil) async -> TemplateBuildCheck {
        let start = Date()
        let specification = template.specification

        func result(values: [String: String] = [:], skipped: String? = nil, failure: String? = nil,
                    builds: [TemplateBuildCheck.Build] = [], output: Path? = nil) -> TemplateBuildCheck {
            TemplateBuildCheck(templateID: template.id, date: start, duration: Date().timeIntervalSince(start),
                               parameterValues: values, skippedReason: skipped, failure: failure,
                               builds: builds, outputPath: keepsOutput ? output?.string : nil)
        }

        guard Self.isBuildable(specification) else {
            return result(skipped: "\(specification.type.category) templates produce nothing to build.")
        }

        let resolvedParameters: [BootstrappParameter]
        do {
            resolvedParameters = try parameters ?? Self.sampleParameters(for: specification)
        } catch {
            return result(failure: error.localizedDescription)
        }
        let values = Self.describe(resolvedParameters)

        let checkDirectory = workingDirectory.appendingComponent(Self.folderName(for: template.id))
        let outputDirectory = checkDirectory.appendingComponent("Output")
        let derivedData = checkDirectory.appendingComponent("DerivedData")
        let logs = checkDirectory.appendingComponent("Logs")
        let fileManager = FileManager.default
        try? fileManager.removeItem(atPath: checkDirectory.string)
        do {
            try fileManager.createDirectory(atPath: logs.string, withIntermediateDirectories: true)
        } catch {
            return result(values: values, failure: "Can't create \(logs.string): \(error.localizedDescription)")
        }
        defer {
            if !keepsOutput {
                try? fileManager.removeItem(atPath: outputDirectory.string)
                try? fileManager.removeItem(atPath: derivedData.string)
            }
        }

        // Generate.
        progress?(.generating)
        let generatedPath: Path
        do {
            generatedPath = try Bootstrapp(template: template, parameters: resolvedParameters,
                                           packages: packages ?? specification.packages,
                                           outputDirectory: outputDirectory).instantiateTemplate()
        } catch {
            return result(values: values, failure: "Generating the project failed: \(TemplateErrorDescription.describe(error))")
        }
        if Task.isCancelled {
            return result(values: values, failure: "Cancelled.", output: generatedPath)
        }

        // Build.
        switch specification.type {
        case .swiftPackage:
            progress?(.building(platform: "Swift package"))
            let build = await runBuild(platform: "Swift package",
                                       arguments: ["swift", "build", "--scratch-path", derivedData.string],
                                       in: generatedPath, log: logs.appendingComponent("swift-build.log"))
            return result(values: values, builds: [build], output: generatedPath)

        case .xcodeProject:
            progress?(.findingSchemes)
            let project = generatedPath
            let scheme: String
            let platforms: [XcodePlatform]
            do {
                scheme = try await Self.mainScheme(of: project, log: logs.appendingComponent("list.log"))
                platforms = try await Self.platforms(of: project, scheme: scheme,
                                                     log: logs.appendingComponent("build-settings.log"))
            } catch {
                return result(values: values, failure: error.localizedDescription, output: project)
            }
            var builds: [TemplateBuildCheck.Build] = []
            for platform in platforms {
                if Task.isCancelled { break }
                progress?(.building(platform: platform.name))
                let arguments = ["xcodebuild", "-project", project.string, "-scheme", scheme,
                                 "-destination", platform.destination,
                                 "-derivedDataPath", derivedData.string,
                                 "-skipPackagePluginValidation", "-skipMacroValidation",
                                 "CODE_SIGNING_ALLOWED=NO", "build"]
                let logName = "build-\(platform.name.replacingOccurrences(of: " ", with: "-")).log"
                builds.append(await runBuild(platform: platform.name, arguments: arguments,
                                             in: project.deletingLastComponent,
                                             log: logs.appendingComponent(logName)))
            }
            let failure = Task.isCancelled ? "Cancelled." : nil
            return result(values: values, failure: failure, builds: builds, output: project)

        case .general, .generalMetaTemplate, .swiftMetaTemplate, .xcodeMetaTemplate:
            return result(values: values, skipped: "Nothing to build.")
        }
    }

    // MARK: Sample values

    public enum SampleValueError: LocalizedError {
        case noMatchingValue(parameter: String, pattern: String)

        public var errorDescription: String? {
            switch self {
            case .noMatchingValue(let parameter, let pattern):
                return "No sample value for \(parameter) matches /\(pattern)/. Give it a value."
            }
        }
    }

    /// The template's parameters with their default values, and a sample value for each text
    /// parameter that has no default or whose default doesn't match its format. Each sample is
    /// made from the parameter's id (APP_NAME gives "CheckApp"), so two parameters don't get the
    /// same value.
    public static func sampleParameters(for specification: BootstrappSpecification) throws -> [BootstrappParameter] {
        try fillingSampleValues(in: specification.parameters)
    }

    /// The parameters with their current values, and a sample value (as in
    /// ``sampleParameters(for:)``) for each text parameter whose value is empty or doesn't match
    /// its format.
    public static func fillingSampleValues(in parameters: [BootstrappParameter]) throws -> [BootstrappParameter] {
        try parameters.map { parameter in
            guard parameter.type == .string else { return parameter }
            let value = parameter.stringValue
            let regex = parameter.validationRegex
            if !value.isEmpty, regex?.isMatch(value) ?? true {
                return parameter
            }
            let candidates = sampleValueCandidates(forID: parameter.id)
            if let match = candidates.first(where: { regex?.isMatch($0) ?? true }) {
                return parameter.withValue(value: match)
            }
            // A parameter whose switch is off isn't used, so its value doesn't matter.
            if let dependsOn = parameter.dependsOnParameter,
               let other = parameters.first(where: { $0.id == dependsOn }),
               other.type == .bool, !other.boolValue {
                return parameter
            }
            throw SampleValueError.noMatchingValue(parameter: parameter.id, pattern: regex?.pattern ?? ".*")
        }
    }

    static func sampleValueCandidates(forID id: String) -> [String] {
        var words = id.split(separator: "_").map { $0.lowercased() }
        if words.count > 1, words.last == "name" { words.removeLast() }
        let pascal = "Check" + words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        let lower = pascal.lowercased()
        return [pascal, lower, "check_" + words.joined(separator: "_"), "check-" + words.joined(separator: "-"),
                "com.example." + lower, "1.0.0", "1", "check"]
    }

    static func describe(_ parameters: [BootstrappParameter]) -> [String: String] {
        Dictionary(parameters.map { parameter -> (String, String) in
            switch parameter.type {
            case .string: return (parameter.id, parameter.stringValue)
            case .bool: return (parameter.id, parameter.boolValue ? "true" : "false")
            case .option:
                let options = parameter.options
                return (parameter.id, options.indices.contains(parameter.optionValue)
                        ? options[parameter.optionValue] : String(parameter.optionValue))
            }
        }, uniquingKeysWith: { first, _ in first })
    }

    static func folderName(for templateID: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_. "))
        let name = String(templateID.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        return name.isEmpty ? "Template" : name
    }

    // MARK: Xcode projects

    struct XcodePlatform: Hashable {
        let name: String
        let destination: String
    }

    struct XcodeError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The scheme that builds the app: of the project's own schemes (not those of local packages),
    /// one with "Debug" in its name, else one named like the project, else the first.
    static func mainScheme(of project: Path, log: Path) async throws -> String {
        let output = try await ProcessRunner.run(["xcodebuild", "-list", "-json", "-project", project.string],
                                                 in: project.deletingLastComponent, log: log)
        guard output.status == 0,
              let data = jsonData(in: output.text),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = object["project"] as? [String: Any],
              let schemes = info["schemes"] as? [String], !schemes.isEmpty else {
            throw XcodeError(message: "Can't list the generated project's schemes. "
                             + (firstErrors(in: output.text).first ?? "See \(log.string)."))
        }
        let projectName = project.deletingExtension.lastComponent
        let targets = Set(info["targets"] as? [String] ?? [])
        let own = schemes.filter { scheme in targets.contains(where: { scheme.hasPrefix($0) }) }
        let pool = own.isEmpty ? schemes : own
        return pool.first(where: { $0.localizedCaseInsensitiveContains("debug") })
            ?? pool.first(where: { $0 == projectName })
            ?? pool[0]
    }

    /// The platforms the scheme's target supports, each with a generic build destination.
    static func platforms(of project: Path, scheme: String, log: Path) async throws -> [XcodePlatform] {
        let output = try await ProcessRunner.run(["xcodebuild", "-showBuildSettings", "-json",
                                                  "-project", project.string, "-scheme", scheme],
                                                 in: project.deletingLastComponent, log: log)
        guard output.status == 0,
              let data = jsonData(in: output.text),
              let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw XcodeError(message: "Can't read the build settings of scheme \"\(scheme)\". "
                             + (firstErrors(in: output.text).first ?? "See \(log.string)."))
        }
        let projectName = project.deletingExtension.lastComponent
        let entry = entries.first(where: { ($0["target"] as? String) == projectName }) ?? entries.first
        let settings = entry?["buildSettings"] as? [String: Any] ?? [:]
        let supported = (settings["SUPPORTED_PLATFORMS"] as? String ?? settings["PLATFORM_NAME"] as? String ?? "macosx")
            .split(separator: " ").map(String.init)

        let known: [(sdks: Set<String>, platform: XcodePlatform)] = [
            (["macosx"], XcodePlatform(name: "macOS", destination: "generic/platform=macOS")),
            (["iphoneos", "iphonesimulator"], XcodePlatform(name: "iOS", destination: "generic/platform=iOS Simulator")),
            (["xros", "xrsimulator"], XcodePlatform(name: "visionOS", destination: "generic/platform=visionOS Simulator")),
            (["appletvos", "appletvsimulator"], XcodePlatform(name: "tvOS", destination: "generic/platform=tvOS Simulator")),
            (["watchos", "watchsimulator"], XcodePlatform(name: "watchOS", destination: "generic/platform=watchOS Simulator")),
        ]
        let platforms = known.filter { !$0.sdks.isDisjoint(with: supported) }.map(\.platform)
        guard !platforms.isEmpty else {
            throw XcodeError(message: "Scheme \"\(scheme)\" supports no known platform (\(supported.joined(separator: " "))).")
        }
        return platforms
    }

    /// xcodebuild may print warnings before the JSON, some with braces in them
    /// (`{ platform:macOS, arch:arm64, ... }`), so this tries each line that starts with
    /// `{` or `[` and returns the rest of the text from the first one that parses.
    static func jsonData(in text: String) -> Data? {
        var lineStart = text.startIndex
        while lineStart < text.endIndex {
            if text[lineStart] == "{" || text[lineStart] == "[",
               let data = String(text[lineStart...]).data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) != nil {
                return data
            }
            guard let newline = text[lineStart...].firstIndex(of: "\n") else { break }
            lineStart = text.index(after: newline)
        }
        return nil
    }

    // MARK: Building

    private func runBuild(platform: String, arguments: [String], in directory: Path, log: Path) async -> TemplateBuildCheck.Build {
        do {
            let output = try await ProcessRunner.run(arguments, in: directory, log: log)
            let succeeded = output.status == 0
            var errors = Self.firstErrors(in: output.text)
            if !succeeded, errors.isEmpty {
                errors = ["The build failed (exit status \(output.status)) without an error line. See the log."]
            }
            return TemplateBuildCheck.Build(platform: platform, command: arguments, succeeded: succeeded,
                                            errors: succeeded ? [] : errors, logPath: log.string)
        } catch {
            return TemplateBuildCheck.Build(platform: platform, command: arguments, succeeded: false,
                                            errors: [error.localizedDescription], logPath: log.string)
        }
    }

    /// The first distinct error lines in a build log: errors at a file and line first, then
    /// general ones like "error: Build failed". Terminal color codes are removed.
    static func firstErrors(in text: String, limit: Int = 10) -> [String] {
        var seen: Set<String> = []
        var located: [String] = []
        var general: [String] = []
        for line in withoutColorCodes(text).split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isLocated = trimmed.contains(": error:")
            guard isLocated || trimmed.hasPrefix("error:") else { continue }
            guard seen.insert(trimmed).inserted else { continue }
            if isLocated { located.append(trimmed) } else { general.append(trimmed) }
        }
        return Array((located + general).prefix(limit))
    }

    static func withoutColorCodes(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
    }
}

// MARK: - Running processes

enum ProcessRunner {

    struct Output {
        let status: Int32
        let text: String
    }

    /// Runs `xcrun` with the arguments, writing its output to the log. Cancelling the task
    /// terminates the process.
    static func run(_ arguments: [String], in directory: Path, log: Path) async throws -> Output {
        FileManager.default.createFile(atPath: log.string, contents: nil)
        let handle = try FileHandle(forWritingTo: log.url)
        defer { try? handle.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = arguments
        process.currentDirectoryURL = directory.url
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["NO_COLOR"] = "1"
        environment["TERM"] = "dumb"
        process.environment = environment

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { process in
                    continuation.resume(returning: process.terminationStatus)
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            process.terminate()
        }
        let text = (try? String(contentsOf: log.url, encoding: .utf8)) ?? ""
        return Output(status: status, text: text)
    }
}
