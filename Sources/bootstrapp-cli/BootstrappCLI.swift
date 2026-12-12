import ArgumentParser
import BootstrappKit
import Foundation

/// Command-line interface for instantiating projects from Bootstrapp template bundles.
///
/// Usage:
/// ```
/// bootstrapp-cli <template-path> --param KEY=VALUE --verbose
/// bootstrapp-cli <template-path> --build-check
/// ```
@main
struct BootstrappCLI: AsyncParsableCommand {

    static let configuration = CommandConfiguration(
        commandName: "bootstrapp-cli",
        abstract: "Instantiate a project from a Bootstrapp template bundle."
    )

    /// Path to the template bundle directory containing `Bootstrapp.json`.
    @Argument(help: "Path to the template bundle directory.")
    var templatePath: String

    /// Parameter overrides in `KEY=VALUE` format. Can be repeated.
    @Option(name: .long, parsing: .upToNextOption, help: "Parameter value in KEY=VALUE format. Repeatable.")
    var param: [String] = []

    /// Additional Swift package dependencies in `NAME,URL,VERSION` format. Can be repeated.
    @Option(name: .long, parsing: .upToNextOption, help: "Swift package in NAME,URL,VERSION format. Repeatable.")
    var package: [String] = []

    /// Names of spec-defined packages to exclude. Can be repeated.
    @Option(name: .long, parsing: .upToNextOption, help: "Exclude a spec-defined package by name. Repeatable.")
    var excludePackage: [String] = []

    /// An optional directory to create the project directory in, instead of
    /// `$TMPDIR/Results/YYYY-MM-DD/`.
    @Option(name: .long, help: "Directory to create the project in (default: $TMPDIR/Results/YYYY-MM-DD). Must not already contain a directory with the project's name.")
    var outputDir: String?

    /// When set, checks the template for mistakes instead of instantiating it.
    @Flag(name: .long, help: "Check the template for mistakes instead of instantiating it. Exits with status 1 if there are errors.")
    var validate: Bool = false

    /// When set, lists what instantiation would write instead of writing it.
    @Flag(name: .long, help: "List the files instantiation would write, with the given parameters, without writing anything.")
    var dryRun: Bool = false

    /// When set, generates a project with sample values and builds it.
    @Flag(name: .long, help: "Generate a project (sample values for text parameters without a valid value; --param wins) and build it: swift build for Swift packages, xcodebuild for each platform of an Xcode project. Exits with status 1 if a build fails. Works in --output-dir (kept) or a temporary folder (removed, except the logs).")
    var buildCheck: Bool = false

    /// When set, prints detailed progress information during instantiation.
    @Flag(name: .long, help: "Print progress information.")
    var verbose: Bool = false

    /// Loads the template, applies parameter and package overrides, and runs
    /// the instantiation pipeline. Prints the output path on success.
    func run() async throws {
        let bundleURL = URL(fileURLWithPath: (templatePath as NSString).expandingTildeInPath)
            .standardizedFileURL

        // Load specification
        let specURL = bundleURL.appendingPathComponent("Bootstrapp.json")
        guard FileManager.default.fileExists(atPath: specURL.path) else {
            throw ValidationError("Bootstrapp.json not found in \(bundleURL.path)")
        }

        if verbose {
            print("Loading specification from \(specURL.path)")
        }

        let specData = try Data(contentsOf: specURL)
        let specification = try JSONDecoder().decode(BootstrappSpecification.self, from: specData)

        // Check for Presets directory
        let presetsURL = bundleURL.appendingPathComponent("Presets")
        let presetsPath: Path?
        if FileManager.default.fileExists(atPath: presetsURL.path) {
            presetsPath = Path(presetsURL.path)
        } else {
            presetsPath = nil
        }

        // Build template
        let template = BootstrappTemplate(
            id: specification.id,
            url: bundleURL,
            specification: specification,
            document: nil,
            previewImageFiles: [],
            presetsPath: presetsPath
        )

        if verbose {
            print("Template: \(specification.id)")
            print("Type: \(specification.type)")
            if case .xcodeProject = specification.type {
                print("Project format: \(specification.projectFormat.rawValue)")
            }
            print("Parameters: \(specification.parameters.map(\.id).joined(separator: ", "))")
        }

        if validate {
            let issues = BootstrappTemplateValidator(template: template).validate()
            for issue in issues {
                let location = issue.line.map { "\(issue.file):\($0)" } ?? issue.file
                print("\(location): \(issue.severity.rawValue): \(issue.message)")
            }
            let errors = issues.filter { $0.severity == .error }.count
            print("\(errors) error(s), \(issues.count - errors) warning(s)")
            if errors > 0 {
                throw ExitCode.failure
            }
            return
        }

        // Apply parameter overrides
        var parameters = specification.parameters
        for paramString in param {
            guard let equalsIndex = paramString.firstIndex(of: "=") else {
                throw ValidationError("Invalid parameter format '\(paramString)'. Expected KEY=VALUE.")
            }
            let key = String(paramString[paramString.startIndex..<equalsIndex])
            let value = String(paramString[paramString.index(after: equalsIndex)...])

            guard let index = parameters.firstIndex(where: { $0.id == key }) else {
                throw ValidationError("Unknown parameter '\(key)'. Available: \(parameters.map(\.id).joined(separator: ", "))")
            }

            let parameter = parameters[index]
            switch parameter.type {
            case .string:
                parameters[index] = parameter.withValue(value: value)
            case .bool:
                parameters[index] = parameter.withValue(value: value.lowercased() == "true")
            case .option:
                if let intValue = Int(value) {
                    parameters[index] = parameter.withValue(value: intValue)
                } else if let optionIndex = parameter.options.firstIndex(of: value) {
                    parameters[index] = parameter.withValue(value: optionIndex)
                } else {
                    throw ValidationError(
                        "Invalid option value '\(value)' for parameter '\(key)'. "
                        + "Available options: \(parameter.options.joined(separator: ", "))"
                    )
                }
            }

            if verbose {
                print("  \(key) = \(value)")
            }
        }

        // Build packages: start with spec-defined packages, exclude any requested, then append CLI extras
        var packages = specification.packages
        if !excludePackage.isEmpty {
            if verbose {
                print("Excluding packages: \(excludePackage.joined(separator: ", "))")
            }
            packages.removeAll { excludePackage.contains($0.name) }
        }
        for packageString in package {
            let parts = packageString.split(separator: ",", maxSplits: 2).map(String.init)
            guard parts.count == 3 else {
                throw ValidationError("Invalid package format '\(packageString)'. Expected NAME,URL,VERSION.")
            }
            packages.append(BootstrappPackage(name: parts[0], url: parts[1], version: parts[2]))
        }

        if verbose {
            if packages.isEmpty {
                print("Packages: (none)")
            } else {
                print("Packages:")
                for pkg in packages {
                    print("  - \(pkg.name) \(pkg.url) \(pkg.version)")
                }
            }
        }

        // Run the pipeline
        if verbose {
            print("Instantiating template...")
        }

        // Resolve the output directory now, relative to the current directory,
        // since project generation may change the current directory.
        let outputDirectory = outputDir.map { path in
            Path(URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path)
        }
        if verbose, let outputDirectory {
            print("Output directory: \(outputDirectory.string)")
        }

        if buildCheck {
            try await runBuildCheck(template: template, parameters: parameters, packages: packages,
                                    outputDirectory: outputDirectory)
            return
        }

        let bootstrapp = Bootstrapp(
            template: template,
            parameters: parameters,
            packages: packages,
            outputDirectory: outputDirectory
        )
        if dryRun {
            let preview = try bootstrapp.preview()
            print("\(preview.outputDirectoryName)/")
            for entry in preview.entries {
                let name = entry.renderedPath + (entry.isDirectory ? "/" : "")
                var notes: [String] = []
                if let reason = entry.exclusionReason { notes.append("excluded, \(reason)") }
                if entry.isParametrized { notes.append("rendered") }
                if let error = entry.error { notes.append("error: \(error)") }
                let marker = entry.isIncluded ? "  " : "- "
                print(marker + name + (notes.isEmpty ? "" : "  [\(notes.joined(separator: "; "))]"))
            }
            return
        }

        let outputPath = try bootstrapp.instantiateTemplate()

        if verbose {
            print("Output: \(outputPath.string)")
        }

        print(outputPath.string)
    }

    // MARK: - Build check

    private func runBuildCheck(template: BootstrappTemplate, parameters given: [BootstrappParameter],
                               packages: [BootstrappPackage], outputDirectory: Path?) async throws {
        guard TemplateBuildChecker.isBuildable(template.specification) else {
            print("\(template.specification.type.category) templates produce nothing to build.")
            return
        }
        let parameters: [BootstrappParameter]
        do {
            parameters = try TemplateBuildChecker.fillingSampleValues(in: given)
        } catch {
            throw ValidationError(error.localizedDescription)
        }
        let workingDirectory = outputDirectory
            ?? Path(NSTemporaryDirectory()).appendingComponent("bootstrapp-build-check-\(UUID().uuidString.prefix(8))")
        let checker = TemplateBuildChecker(workingDirectory: workingDirectory, keepsOutput: outputDirectory != nil)

        if verbose {
            for parameter in parameters where parameter.type == .string {
                print("  \(parameter.id) = \(parameter.stringValue)")
            }
        }
        let check = await checker.check(template, parameters: parameters, packages: packages) { stage in
            switch stage {
            case .generating: print("Generating...")
            case .findingSchemes: print("Finding the scheme and platforms...")
            case .building(let platform): print("Building (\(platform))...")
            }
        }

        if let failure = check.failure {
            print("error: \(failure)")
        }
        for build in check.builds {
            print("\(build.platform): \(build.succeeded ? "succeeded" : "FAILED")")
            for error in build.errors {
                print("  \(error)")
            }
            if !build.succeeded || verbose {
                print("  Log: \(build.logPath)")
            }
        }
        if let output = check.outputPath {
            print("Output: \(output)")
        }
        print(String(format: "%@ in %.0f s", check.succeeded ? "Build check passed" : "Build check FAILED", check.duration))
        if !check.succeeded {
            throw ExitCode.failure
        }
    }
}
