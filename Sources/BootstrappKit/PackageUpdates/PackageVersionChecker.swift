//
//  Copyright © 2026 Apparata AB. All rights reserved.
//

import Foundation

/// The result of checking one package for a newer version.
public struct PackageUpdate: Identifiable, Sendable {

    public enum Status: Sendable, Equatable {
        /// The current version is the latest stable version.
        case upToDate
        /// A newer version with the same major version (or a 0.x minor bump).
        case minorOrPatch
        /// A newer version that is likely to contain breaking changes.
        case major
        /// No newer version could be determined (e.g. no version tags, or the
        /// current version is not a version number).
        case unknown(String)
    }

    public var id: String { package.name }

    /// The package as currently specified by the template.
    public let package: BootstrappPackage

    /// The latest stable version found, if any.
    public let latestVersion: String?

    public let status: Status

    /// `true` if `latestVersion` is newer than the current version.
    public var isUpdateAvailable: Bool {
        status == .minorOrPatch || status == .major
    }
}

/// Looks up the latest stable version of Swift packages from their git
/// repositories.
///
/// Uses the git "smart HTTP" protocol (the same request `git ls-remote` makes)
/// over plain HTTPS, so it does not need `git` to be installed, is not subject
/// to GitHub API rate limits, and works with any git host.
///
/// Only tags that are plain version numbers (`1.2.3`, `1.2`, optionally with a
/// `v` prefix) count as stable versions; pre-release tags are ignored.
public struct PackageVersionChecker: Sendable {

    public enum Error: Swift.Error, LocalizedError {
        case invalidRepositoryURL(String)
        case badResponse(String, Int)

        public var errorDescription: String? {
            switch self {
            case .invalidRepositoryURL(let url):
                return "Invalid repository URL: \(url)"
            case .badResponse(let url, let statusCode):
                return "The repository at \(url) responded with HTTP status \(statusCode)."
            }
        }
    }

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Checks all packages concurrently. The result is in the same order as `packages`.
    public func checkForUpdates(_ packages: [BootstrappPackage]) async -> [PackageUpdate] {
        await withTaskGroup(of: (Int, PackageUpdate).self) { group in
            for (index, package) in packages.enumerated() {
                group.addTask {
                    (index, await checkForUpdate(package))
                }
            }
            var updates = [PackageUpdate?](repeating: nil, count: packages.count)
            for await (index, update) in group {
                updates[index] = update
            }
            return updates.compactMap { $0 }
        }
    }

    /// Checks a single package.
    public func checkForUpdate(_ package: BootstrappPackage) async -> PackageUpdate {
        let latest: String?
        do {
            latest = try await latestVersion(ofRepository: package.url)
        } catch {
            return PackageUpdate(package: package, latestVersion: nil,
                                 status: .unknown(error.localizedDescription))
        }
        guard let latest else {
            return PackageUpdate(package: package, latestVersion: nil,
                                 status: .unknown("The repository has no version tags."))
        }
        return PackageUpdate(package: package, latestVersion: latest,
                             status: Self.status(current: package.version, latest: latest))
    }

    /// Returns the latest stable version tag (without any `v` prefix), or `nil`
    /// if the repository has no version tags.
    public func latestVersion(ofRepository repositoryURL: String) async throws -> String? {
        let refsURL = try Self.refsURL(for: repositoryURL)
        var request = URLRequest(url: refsURL)
        request.setValue("git/2.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
            throw Error.badResponse(repositoryURL, httpResponse.statusCode)
        }
        let versions = Self.versionTags(inRefsAdvertisement: String(decoding: data, as: UTF8.self))
        return versions.max { Self.isVersion($0, olderThan: $1) }
    }

    // MARK: - Helpers

    static func refsURL(for repositoryURL: String) throws -> URL {
        var string = repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while string.hasSuffix("/") {
            string.removeLast()
        }
        if !string.hasSuffix(".git") {
            string += ".git"
        }
        guard let url = URL(string: string + "/info/refs?service=git-upload-pack"),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host != nil else {
            throw Error.invalidRepositoryURL(repositoryURL)
        }
        return url
    }

    /// Extracts version tags from a git smart HTTP ref advertisement.
    static func versionTags(inRefsAdvertisement text: String) -> [String] {
        let pattern = #"refs/tags/v?(\d+(?:\.\d+){1,2})(?:\^\{\})?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        var versions = Set<String>()
        for match in regex.matches(in: text, range: range) {
            if let versionRange = Range(match.range(at: 1), in: text) {
                versions.insert(String(text[versionRange]))
            }
        }
        return Array(versions)
    }

    static func parts(of version: String) -> [Int]? {
        let trimmed = version.hasPrefix("v") ? String(version.dropFirst()) : version
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count >= 1, !parts.contains(nil) else {
            return nil
        }
        // Pad so that "1.0" and "1.0.0" compare as equal.
        return parts.compactMap { $0 } + Array(repeating: 0, count: max(0, 3 - parts.count))
    }

    static func isVersion(_ lhs: String, olderThan rhs: String) -> Bool {
        guard let l = parts(of: lhs), let r = parts(of: rhs) else {
            return false
        }
        return l.lexicographicallyPrecedes(r)
    }

    static func status(current: String, latest: String) -> PackageUpdate.Status {
        guard let currentParts = parts(of: current), let latestParts = parts(of: latest) else {
            return .unknown("\"\(current)\" is not a version number.")
        }
        guard currentParts.lexicographicallyPrecedes(latestParts) else {
            return .upToDate
        }
        // Semantic versioning: a major bump, or a minor bump below 1.0, may break.
        if latestParts[0] != currentParts[0] {
            return .major
        }
        if currentParts[0] == 0 && latestParts[1] != currentParts[1] {
            return .major
        }
        return .minorOrPatch
    }
}
