//
//  Copyright © 2026 Apparata AB. All rights reserved.
//

import Foundation
import TemplateKit

/// A problem found in a template by ``BootstrappTemplateValidator``.
public struct BootstrappTemplateIssue: Sendable, Hashable, Identifiable {

    public enum Severity: String, Sendable, Hashable, Comparable {
        /// The template fails to instantiate, or produces the wrong output.
        case error
        /// Probably a mistake, but instantiation works.
        case warning

        public static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs == .error && rhs == .warning
        }
    }

    public let severity: Severity

    public let message: String

    /// `Bootstrapp.json`, or a path relative to the template's `Content` folder.
    public let file: String

    /// The 1-based line in ``file``, when known.
    public let line: Int?

    public var id: String { "\(severity.rawValue)|\(file)|\(line ?? 0)|\(message)" }

    public init(severity: Severity, message: String, file: String, line: Int? = nil) {
        self.severity = severity
        self.message = message
        self.file = file
        self.line = line
    }
}

/// Checks a template for mistakes that instantiation would otherwise fail on, or pass over
/// without a word: tags that don't parse, unbalanced `if`/`for`, names that aren't parameters
/// or substitutions, include rules for paths that don't exist, unused parameters, and files
/// with tags that aren't rendered. Finally it renders every file with the parameters'
/// default values, as instantiation would, without writing anything.
public struct BootstrappTemplateValidator {

    public static let specificationFile = "Bootstrapp.json"

    private static let builtInNames: Set<String> = [
        "CURRENT_TIME", "CURRENT_DATETIME", "CURRENT_DATE", "CURRENT_YEAR", "TEMPLATE_VERSION", "packages"
    ]

    private static let transformers: Set<String> = [
        "lowercased", "uppercased", "uppercasingFirstLetter", "lowercasingFirstLetter",
        "trimmed", "removingWhitespace", "collapsingWhitespace"
    ]

    /// Text files larger than this aren't searched for stray tags.
    private static let maxScannedFileSize = 2_000_000

    public let template: BootstrappTemplate

    private var specification: BootstrappSpecification { template.specification }

    public init(template: BootstrappTemplate) {
        self.template = template
    }

    /// Every problem found, errors first, then by file and line.
    public func validate() -> [BootstrappTemplateIssue] {
        var collector = Collector(knownNames: knownNames)
        checkParameters(&collector)
        checkInclusionRules(&collector)
        checkSpecificationTemplates(&collector)
        checkContent(&collector)
        checkUnusedParameters(&collector)
        if !collector.issues.contains(where: { $0.severity == .error }) {
            checkTrialRender(&collector)
        }
        return collector.issues.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity < rhs.severity }
            if lhs.file != rhs.file {
                if lhs.file == Self.specificationFile { return true }
                if rhs.file == Self.specificationFile { return false }
                return lhs.file.localizedStandardCompare(rhs.file) == .orderedAscending
            }
            return (lhs.line ?? 0) < (rhs.line ?? 0)
        }
    }

    private var knownNames: Set<String> {
        Self.builtInNames
            .union(specification.substitutions.keys)
            .union(specification.parameters.map(\.id))
    }

    // MARK: - Collector

    private struct Collector {
        let knownNames: Set<String>
        var issues: [BootstrappTemplateIssue] = []
        var usedNames: Set<String> = []

        mutating func error(_ message: String, _ file: String, line: Int? = nil) {
            issues.append(.init(severity: .error, message: message, file: file, line: line))
        }

        mutating func warning(_ message: String, _ file: String, line: Int? = nil) {
            issues.append(.init(severity: .warning, message: message, file: file, line: line))
        }

        /// Checks a scanned string's tags and records the names it uses.
        mutating func add(_ scanner: TemplateTagScanner, file: String, isFileName: Bool = false) {
            let where_ = isFileName ? "In the name: " : ""
            for problem in scanner.problems {
                error(where_ + problem.message, file, line: isFileName ? nil : problem.line)
            }
            for reference in scanner.references {
                guard let name = reference.path.first else { continue }
                if reference.loopVariables.contains(name) { continue }
                usedNames.insert(name)
                if !knownNames.contains(name) {
                    error(where_ + "\"\(reference.path.joined(separator: "."))\" isn't a parameter, substitution or built-in variable.",
                          file, line: isFileName ? nil : reference.line)
                }
            }
            for transformer in scanner.transformers where !BootstrappTemplateValidator.transformers.contains(transformer.name) {
                warning(where_ + "Unknown transformer \"#\(transformer.name)\", which is ignored.",
                        file, line: isFileName ? nil : transformer.line)
            }
        }
    }

    // MARK: - Specification

    private func checkParameters(_ collector: inout Collector) {
        let file = Self.specificationFile
        var seen: Set<String> = []
        let parameters = specification.parameters
        for parameter in parameters {
            if !seen.insert(parameter.id).inserted {
                collector.error("More than one parameter has the id \"\(parameter.id)\".", file)
            }
            if let dependsOn = parameter.dependsOnParameter {
                if dependsOn == parameter.id {
                    collector.error("Parameter \"\(parameter.id)\" depends on itself.", file)
                } else if !parameters.contains(where: { $0.id == dependsOn }) {
                    collector.error("Parameter \"\(parameter.id)\" depends on \"\(dependsOn)\", which isn't a parameter.", file)
                }
            }
            switch parameter.type {
            case .option:
                if parameter.options.isEmpty {
                    collector.error("Option parameter \"\(parameter.id)\" has no options.", file)
                } else if !parameter.options.indices.contains(parameter.defaultOptionValue) {
                    collector.error("Option parameter \"\(parameter.id)\" has default \(parameter.defaultOptionValue), but only \(parameter.options.count) options (counted from 0).", file)
                }
            case .string:
                let value = parameter.defaultStringValue
                if !value.isEmpty, let regex = parameter.validationRegex, !regex.isMatch(value) {
                    collector.warning("The default value of \"\(parameter.id)\" doesn't match its validationRegex, so the form starts out invalid.", file)
                }
                var seenSuggestions: Set<String> = []
                for suggestion in parameter.suggestions {
                    if !seenSuggestions.insert(suggestion.value).inserted {
                        collector.warning("\"\(parameter.id)\" suggests \"\(suggestion.value)\" more than once.", file)
                    } else if suggestion.value.isEmpty {
                        collector.warning("\"\(parameter.id)\" has an empty suggestion.", file)
                    } else if let regex = parameter.validationRegex, !regex.isMatch(suggestion.value) {
                        collector.warning("\"\(parameter.id)\" suggests \"\(suggestion.value)\", which doesn't match its validationRegex.", file)
                    }
                }
            case .bool:
                break
            }
            if parameter.type != .string, !parameter.suggestions.isEmpty {
                collector.warning("\"\(parameter.id)\" has suggestions, but only String parameters use them.", file)
            }
            if specification.substitutions[parameter.id] != nil {
                collector.warning("\"\(parameter.id)\" is both a substitution and a parameter; the parameter wins.", file)
            }
        }
    }

    private func checkInclusionRules(_ collector: inout Collector) {
        let file = Self.specificationFile
        let content = template.contentPath
        func checkCondition(_ condition: String) {
            do {
                let expression = try ConditionParser().parse(try ConditionLexer().tokenize(condition))
                for path in expression.referencedPaths {
                    guard let name = path.first else { continue }
                    collector.usedNames.insert(name)
                    if !collector.knownNames.contains(name) {
                        collector.error("The include condition \"\(condition)\" uses \"\(path.joined(separator: "."))\", which isn't a parameter, substitution or built-in variable.", file)
                    }
                }
            } catch {
                collector.error("The include condition \"\(condition)\" can't be parsed.", file)
            }
        }
        for rule in specification.includeDirectories {
            checkCondition(rule.condition)
            for directory in rule.directories {
                let path = content + Path(directory)
                if !path.exists {
                    collector.error("includeDirectories names \"\(directory)\", which doesn't exist in Content, so the rule has no effect. Paths are source paths, with their tags as written.", file)
                } else if !path.isDirectory {
                    collector.error("includeDirectories names \"\(directory)\", which is a file. Use includeFiles for files.", file)
                }
            }
        }
        for rule in specification.includeFiles {
            checkCondition(rule.condition)
            for name in rule.files {
                let path = content + Path(name)
                if !path.exists {
                    collector.error("includeFiles names \"\(name)\", which doesn't exist in Content, so the rule has no effect. Paths are source paths, with their tags as written.", file)
                } else if path.isDirectory {
                    collector.error("includeFiles names \"\(name)\", which is a directory. Use includeDirectories for directories.", file)
                }
            }
        }
    }

    private func checkSpecificationTemplates(_ collector: inout Collector) {
        let file = Self.specificationFile
        collector.add(TemplateTagScanner(specification.outputDirectoryName), file: file)
        guard case .xcodeProject(let projectSpecification) = specification.type else { return }
        collector.add(TemplateTagScanner(projectSpecification), file: file)
        let path = template.contentPath + Path(projectSpecification)
        switch specification.projectFormat {
        case .xcodeGen:
            if !path.isFile {
                collector.error("projectSpecification is \"\(projectSpecification)\", but Content has no such file.", file)
            }
        case .json:
            if !path.isDirectory {
                collector.error("projectSpecification is \"\(projectSpecification)\", but Content has no such .xcodeproj folder.", file)
            } else if !(path + "project.xcproj").isFile {
                collector.error("\"\(projectSpecification)\" has no project.xcproj, which the JSON project format needs.", file)
            }
        }
    }

    // MARK: - Content

    private func checkContent(_ collector: inout Collector) {
        let content = template.contentPath
        guard let subpaths = try? content.recursiveContentsOfDirectory(fullPaths: false) else {
            collector.error("The Content folder can't be read.", Self.specificationFile)
            return
        }
        for subpath in subpaths where subpath.lastComponent != ".DS_Store" {
            let file = subpath.internalPath
            collector.add(TemplateTagScanner(file), file: file, isFileName: true)

            let path = content + subpath
            guard !path.isDirectory, subpath.lastComponent != ".ignored-placeholder" else { continue }
            let isParametrized = isParametrizable(subpath)
            guard let data = try? Data(contentsOf: path.url) else {
                collector.error("The file can't be read.", file)
                continue
            }
            guard let string = String(data: data, encoding: .utf8) else {
                if isParametrized {
                    collector.error("The file matches parametrizableFiles, but isn't UTF-8 text, so it can't be rendered.", file)
                }
                continue
            }
            if isParametrized {
                let scanner = TemplateTagScanner(string)
                collector.add(scanner, file: file)
                for imported in scanner.imports where !(content + Path(imported.file)).isFile {
                    collector.error("Imports \"\(imported.file)\", which doesn't exist. Imports are relative to Content.", file, line: imported.line)
                }
            } else if !isMetaTemplate, data.count <= Self.maxScannedFileSize, let line = firstTagLine(in: string) {
                collector.warning("Has template tags, but doesn't match parametrizableFiles, so it is copied without rendering them.", file, line: line)
            }
        }
    }

    /// A meta template's content holds another template, whose tags are left for it.
    private var isMetaTemplate: Bool {
        switch specification.type {
        case .generalMetaTemplate, .swiftMetaTemplate, .xcodeMetaTemplate: true
        default: false
        }
    }

    private func isParametrizable(_ subpath: Path) -> Bool {
        let name = subpath.lastComponent
        return specification.parametrizableFiles.contains { $0.isMatch(name) }
    }

    /// The line of the first thing that parses as a template tag, if any.
    private func firstTagLine(in string: String) -> Int? {
        guard string.contains("<{") else { return nil }
        return TemplateTagScanner(string).tags.first?.line
    }

    private func checkUnusedParameters(_ collector: inout Collector) {
        for parameter in specification.parameters where !collector.usedNames.contains(parameter.id) {
            // A parameter that others depend on is used by the form.
            if specification.parameters.contains(where: { $0.dependsOnParameter == parameter.id }) { continue }
            collector.warning("Parameter \"\(parameter.id)\" isn't used by any file, file name or include rule.", Self.specificationFile)
        }
    }

    // MARK: - Trial render

    /// Renders everything with the parameters' default values, empty strings filled in with
    /// a placeholder, the way instantiation would.
    private func checkTrialRender(_ collector: inout Collector) {
        let parameters = specification.parameters.map { parameter in
            parameter.type == .string && parameter.defaultStringValue.isEmpty
                ? parameter.withValue(value: "Example")
                : parameter
        }
        let bootstrapp = Bootstrapp(template: template, parameters: parameters, packages: specification.packages)
        let preview: BootstrappPreview
        do {
            preview = try bootstrapp.preview()
        } catch {
            collector.error("Rendering with the default values fails: \(TemplateErrorDescription.describe(error))", Self.specificationFile)
            return
        }
        for entry in preview.entries where entry.isIncluded {
            if let error = entry.error {
                collector.error("With the default values, the name can't be rendered: \(error)", entry.sourcePath)
                continue
            }
            guard !entry.isDirectory, entry.isParametrized else { continue }
            do {
                _ = try bootstrapp.previewContent(ofSourcePath: entry.sourcePath)
            } catch {
                collector.error("With the default values, rendering fails: \(error.localizedDescription)", entry.sourcePath)
            }
        }
    }
}
