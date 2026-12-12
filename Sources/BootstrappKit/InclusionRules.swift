//
//  Copyright © 2026 Apparata AB. All rights reserved.
//

import Foundation
import TemplateKit

/// The specification's `includeDirectories` and `includeFiles` rules, evaluated against a
/// context: which content paths are left out, and why.
internal struct InclusionRules {

    /// A path left out of the output, with the condition that was false.
    private struct Exclusion {
        let path: Path
        let condition: String
    }

    private let excludedDirectories: [Exclusion]
    private let excludedFiles: [Exclusion]

    init(specification: BootstrappSpecification, context: Context) throws {
        var excludedDirectories: [Exclusion] = []
        for entry in specification.includeDirectories where try !Self.evaluate(entry.condition, with: context) {
            excludedDirectories += entry.directories.map { Exclusion(path: Path($0), condition: entry.condition) }
        }
        var excludedFiles: [Exclusion] = []
        for entry in specification.includeFiles where try !Self.evaluate(entry.condition, with: context) {
            excludedFiles += entry.files.map { Exclusion(path: Path($0), condition: entry.condition) }
        }
        self.excludedDirectories = excludedDirectories
        self.excludedFiles = excludedFiles
    }

    static func evaluate(_ condition: String, with context: Context) throws -> Bool {
        let tokens = try ConditionLexer().tokenize(condition)
        return try ConditionParser().parse(tokens).evaluate(with: context)
    }

    /// The reason the directory at a content subpath is left out, or `nil` if it is included.
    func exclusion(ofDirectory path: Path) -> String? {
        for excluded in excludedDirectories {
            if path.internalPath == excluded.path.internalPath
                || path.internalPath.hasPrefix(excluded.path.internalPath + "/") {
                return "if: \(excluded.condition)"
            }
        }
        return nil
    }

    /// The reason the file at a content subpath is left out, or `nil` if it is included.
    func exclusion(ofFile path: Path) -> String? {
        if let reason = exclusion(ofDirectory: path) {
            return reason
        }
        if path.lastComponent == ".ignored-placeholder" {
            return "placeholder"
        }
        for excluded in excludedFiles where path.internalPath == excluded.path.internalPath {
            return "if: \(excluded.condition)"
        }
        return nil
    }
}
