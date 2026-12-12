//
//  Copyright © 2026 Apparata AB. All rights reserved.
//

import Foundation
import TemplateKit

/// What instantiating a template with a set of parameter values would produce, worked out
/// without writing anything to disk. Made by ``Bootstrapp/preview()``.
public struct BootstrappPreview: Sendable {

    /// A directory or file in the template's `Content` folder.
    public struct Entry: Sendable, Hashable, Identifiable {

        /// The path relative to the template's `Content` folder, with its template tags.
        public let sourcePath: String

        /// The path relative to the output folder, with its tags rendered. When the name
        /// can't be rendered, this is ``sourcePath``, and ``error`` says why.
        public let renderedPath: String

        public let isDirectory: Bool

        /// Why the entry is left out of the output (`"if: CONDITION"` for an include rule
        /// whose condition is false), or `nil` if it is included.
        public let exclusionReason: String?

        /// Whether the file's content is rendered as a template (it matches the
        /// specification's `parametrizableFiles`), rather than copied as it is.
        public let isParametrized: Bool

        /// Why the entry's name can't be rendered, if it can't.
        public let error: String?

        public var isIncluded: Bool { exclusionReason == nil }

        public var id: String { sourcePath }
    }

    /// The content of a file, as it would be written.
    public enum Content: Sendable, Hashable {
        /// A text file: rendered, if it is parametrized.
        case text(String)
        /// A file that isn't UTF-8 text.
        case binary(byteCount: Int)
    }

    /// The name of the folder the project is created in.
    public let outputDirectoryName: String

    /// Every directory and file in the template's content, sorted by source path.
    public let entries: [Entry]
}

extension Bootstrapp {

    /// Works out which directories and files instantiation would write, and under which
    /// names, without writing anything. XcodeGen project generation isn't part of it.
    ///
    /// - Throws: When an include rule's condition can't be parsed, or the content folder
    ///   can't be read.
    public func preview() throws -> BootstrappPreview {
        let context = makeContext()
        let contentPath = template.contentPath
        let rules = try InclusionRules(specification: specification, context: context)
        let subpaths = try contentPath.recursiveContentsOfDirectory(fullPaths: false)
            .sorted { $0.internalPath.localizedStandardCompare($1.internalPath) == .orderedAscending }

        let entries = subpaths.compactMap { subpath -> BootstrappPreview.Entry? in
            // Finder metadata is copied too, but is noise in a preview.
            guard subpath.lastComponent != ".DS_Store" else { return nil }
            let isDirectory = (contentPath + subpath).isDirectory
            var renderedPath = subpath.internalPath
            var error: String?
            do {
                renderedPath = try Template(subpath.internalPath).render(context: context)
            } catch let renderError {
                error = TemplateErrorDescription.describe(renderError)
            }
            return BootstrappPreview.Entry(
                sourcePath: subpath.internalPath,
                renderedPath: renderedPath,
                isDirectory: isDirectory,
                exclusionReason: isDirectory
                    ? rules.exclusion(ofDirectory: subpath)
                    : rules.exclusion(ofFile: subpath),
                isParametrized: !isDirectory && shouldParametrizeFile(Path(renderedPath), accordingTo: specification),
                error: error)
        }

        let outputDirectoryName = (try? Template(specification.outputDirectoryName).render(context: context))
            ?? specification.outputDirectoryName
        return BootstrappPreview(outputDirectoryName: outputDirectoryName, entries: entries)
    }

    /// The content a file in the template's `Content` folder would be written with: rendered
    /// if it is parametrized, otherwise as it is.
    ///
    /// - Parameter sourcePath: The file's path relative to the `Content` folder, as in
    ///   ``BootstrappPreview/Entry/sourcePath``.
    /// - Throws: When the file can't be read, or its content can't be rendered.
    public func previewContent(ofSourcePath sourcePath: String) throws -> BootstrappPreview.Content {
        let contentPath = template.contentPath
        let filePath = contentPath + Path(sourcePath)
        let data = try Data(contentsOf: filePath.url)
        guard let string = String(data: data, encoding: .utf8) else {
            return .binary(byteCount: data.count)
        }
        let context = makeContext()
        let renderedName = (try? Template(sourcePath).render(context: context)) ?? sourcePath
        guard shouldParametrizeFile(Path(renderedName), accordingTo: specification) else {
            return .text(string)
        }
        do {
            return .text(try Template(string).render(context: context, root: contentPath.url))
        } catch {
            throw PreviewError(message: TemplateErrorDescription.describe(error))
        }
    }
}

/// An error rendering a file for a preview, with a readable message.
public struct PreviewError: Error, LocalizedError, Sendable {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}
