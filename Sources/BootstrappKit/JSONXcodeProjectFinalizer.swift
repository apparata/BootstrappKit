//
//  Copyright © 2026 Apparata AB. All rights reserved.
//

import Foundation

/// Finishes an Xcode project that uses the JSON project format introduced in
/// Xcode 27.2 (`<Name>.xcodeproj/project.xcproj`).
///
/// Unlike the XcodeGen path, nothing is generated here: the template ships the
/// `.xcodeproj` directory as ordinary parametrized content, which has already
/// been rendered into the output directory. This type checks that the rendered
/// project file exists and parses, and adds the file header template.
internal class JSONXcodeProjectFinalizer {

    enum Error: Swift.Error, LocalizedError {
        case projectIsNotAnXcodeProject(String)
        case projectFileDoesNotExist(String)
        case invalidProjectFile(String, underlying: Swift.Error)

        var errorDescription: String? {
            switch self {
            case .projectIsNotAnXcodeProject(let path):
                return "The project specification must name an .xcodeproj directory: \(path)"
            case .projectFileDoesNotExist(let path):
                return "The template did not produce a JSON project file at \(path)"
            case .invalidProjectFile(let path, let underlying):
                return "The rendered JSON project file at \(path) is not valid: \(underlying.localizedDescription)"
            }
        }
    }

    static let projectFileName = "project.xcproj"

    init() {
        //
    }

    /// - Parameters:
    ///   - xcodeProjectPath: Path to the rendered `.xcodeproj` directory.
    ///   - context: Template context, used for the file header template.
    /// - Returns: The path to the `.xcodeproj` directory.
    func finalize(xcodeProjectPath: Path, context: Context) throws -> Path {

        guard xcodeProjectPath.extension == "xcodeproj" else {
            throw Error.projectIsNotAnXcodeProject(xcodeProjectPath.string)
        }

        let projectFilePath = xcodeProjectPath.appendingComponent(Self.projectFileName)
        guard projectFilePath.isFile else {
            throw Error.projectFileDoesNotExist(projectFilePath.string)
        }

        try validate(projectFileAt: projectFilePath)

        try XcodeProjectHeaderTemplate.write(under: xcodeProjectPath, context: context, overwrite: false)

        print("Created project at \(xcodeProjectPath)")

        return xcodeProjectPath
    }

    /// The JSON project format allows trailing commas, so parse as JSON5.
    private func validate(projectFileAt path: Path) throws {
        do {
            let data = try Data(contentsOf: path.url)
            let object = try JSONSerialization.jsonObject(with: data, options: [.json5Allowed])
            guard object is [String: Any] else {
                throw CocoaError(.propertyListReadCorrupt, userInfo: [
                    NSLocalizedDescriptionKey: "The top level of the project file is not an object."
                ])
            }
        } catch {
            throw Error.invalidProjectFile(path.string, underlying: error)
        }
    }
}
