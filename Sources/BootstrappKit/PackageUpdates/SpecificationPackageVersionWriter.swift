//
//  Copyright © 2026 Apparata AB. All rights reserved.
//

import Foundation

/// Updates package versions in a template's `Bootstrapp.json`.
///
/// The file is edited as text, touching only the `"version"` values of the
/// affected entries in the `"packages"` array, so indentation, key order and
/// anything else in the file are preserved and the diff stays minimal. The
/// result is decoded before it is written, to make sure it is still a valid
/// specification with the expected versions.
public struct SpecificationPackageVersionWriter {

    public enum Error: Swift.Error, LocalizedError {
        case noPackagesArray
        case packageNotFound(String)
        case ambiguousPackage(String)
        case invalidVersion(String)
        case verificationFailed(String)

        public var errorDescription: String? {
            switch self {
            case .noPackagesArray:
                return "The specification has no \"packages\" array."
            case .packageNotFound(let name):
                return "The package \"\(name)\" was not found in the specification."
            case .ambiguousPackage(let name):
                return "The package \"\(name)\" occurs more than once in the specification."
            case .invalidVersion(let version):
                return "\"\(version)\" is not a valid version."
            case .verificationFailed(let reason):
                return "The updated specification could not be verified: \(reason)"
            }
        }
    }

    public init() {
        //
    }

    /// Updates the versions of the given packages (keyed by package name) in
    /// the `Bootstrapp.json` file at `url`, and writes the file atomically.
    public func updateVersions(_ versions: [String: String], inSpecificationAt url: URL) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        let updatedText = try updatingVersions(versions, in: text)
        try updatedText.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Returns `text` with the versions of the given packages (keyed by package
    /// name) replaced.
    public func updatingVersions(_ versions: [String: String], in text: String) throws -> String {
        for version in versions.values {
            guard version.range(of: #"^\d+(\.\d+)*$"#, options: .regularExpression) != nil else {
                throw Error.invalidVersion(version)
            }
        }

        guard let packagesRange = Self.packagesArrayRange(in: text) else {
            throw Error.noPackagesArray
        }

        var result = text
        // Package entries are flat objects. Edit from the end so earlier ranges stay valid.
        let entries = Self.objectRanges(in: text, within: packagesRange)
        var found = Set<String>()
        for entry in entries.reversed() {
            let object = String(text[entry])
            guard let name = Self.stringValue(forKey: "name", in: object),
                  let newVersion = versions[name] else {
                continue
            }
            if found.contains(name) {
                throw Error.ambiguousPackage(name)
            }
            found.insert(name)
            let updatedObject = try Self.replacingStringValue(forKey: "version", with: newVersion, in: object)
            result.replaceSubrange(entry, with: updatedObject)
        }

        if let missing = versions.keys.sorted().first(where: { !found.contains($0) }) {
            throw Error.packageNotFound(missing)
        }

        try verify(result, expectedVersions: versions)
        return result
    }

    // MARK: - Verification

    private func verify(_ text: String, expectedVersions: [String: String]) throws {
        let specification: BootstrappSpecification
        do {
            specification = try JSONDecoder().decode(BootstrappSpecification.self, from: Data(text.utf8))
        } catch {
            throw Error.verificationFailed(error.localizedDescription)
        }
        for (name, version) in expectedVersions {
            guard specification.packages.first(where: { $0.name == name })?.version == version else {
                throw Error.verificationFailed("\(name) does not have version \(version).")
            }
        }
    }

    // MARK: - Scanning

    /// The range between the brackets of the top-level `"packages": [ ... ]`.
    private static func packagesArrayRange(in text: String) -> Range<String.Index>? {
        guard let keyRange = text.range(of: #""packages"\s*:\s*\["#, options: .regularExpression) else {
            return nil
        }
        var depth = 1
        var inString = false
        var isEscaped = false
        var index = keyRange.upperBound
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "[" {
                depth += 1
            } else if character == "]" {
                depth -= 1
                if depth == 0 {
                    return keyRange.upperBound..<index
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// Ranges of the top-level `{ ... }` objects within `range`.
    private static func objectRanges(in text: String, within range: Range<String.Index>) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var depth = 0
        var start: String.Index?
        var inString = false
        var isEscaped = false
        var index = range.lowerBound
        while index < range.upperBound {
            let character = text[index]
            if inString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "{" {
                if depth == 0 {
                    start = index
                }
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0, let objectStart = start {
                    ranges.append(objectStart..<text.index(after: index))
                    start = nil
                }
            }
            index = text.index(after: index)
        }
        return ranges
    }

    private static func keyValuePattern(forKey key: String) -> String {
        #"("\#(NSRegularExpression.escapedPattern(for: key))"\s*:\s*")((?:[^"\\]|\\.)*)(")"#
    }

    private static func stringValue(forKey key: String, in object: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: keyValuePattern(forKey: key)),
              let match = regex.firstMatch(in: object, range: NSRange(object.startIndex..., in: object)),
              let valueRange = Range(match.range(at: 2), in: object) else {
            return nil
        }
        return String(object[valueRange])
    }

    private static func replacingStringValue(forKey key: String, with value: String, in object: String) throws -> String {
        let regex = try NSRegularExpression(pattern: keyValuePattern(forKey: key))
        let range = NSRange(object.startIndex..., in: object)
        guard regex.numberOfMatches(in: object, range: range) == 1 else {
            throw Error.verificationFailed("Expected exactly one \"\(key)\" in a package entry.")
        }
        let template = "$1" + NSRegularExpression.escapedTemplate(for: value) + "$3"
        return regex.stringByReplacingMatches(in: object, range: range, withTemplate: template)
    }
}
