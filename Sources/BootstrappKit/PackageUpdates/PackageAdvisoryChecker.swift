//
//  Copyright © 2026 Apparata AB. All rights reserved.
//

import Foundation

/// A published security advisory that affects a package version.
public struct PackageAdvisory: Identifiable, Hashable, Codable, Sendable {

    public enum Severity: String, Comparable, Codable, Sendable, CaseIterable {
        case unknown
        case low
        case medium
        case high
        case critical

        public static func < (lhs: Severity, rhs: Severity) -> Bool {
            allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
        }
    }

    public var id: String { identifier }

    /// The GitHub advisory id, e.g. `GHSA-hg88-v3cw-3qrh`.
    public let identifier: String

    /// The CVE id, if the advisory has one.
    public let cve: String?

    public let summary: String

    public let severity: Severity

    /// The affected versions as the advisory states them, e.g. `<= 2.9.1`.
    public let vulnerableVersionRange: String?

    /// The first version with the fix, if the advisory names one.
    public let firstPatchedVersion: String?

    /// The advisory's page on github.com.
    public let url: URL?

    public init(identifier: String,
                cve: String? = nil,
                summary: String,
                severity: Severity,
                vulnerableVersionRange: String? = nil,
                firstPatchedVersion: String? = nil,
                url: URL? = nil) {
        self.identifier = identifier
        self.cve = cve
        self.summary = summary
        self.severity = severity
        self.vulnerableVersionRange = vulnerableVersionRange
        self.firstPatchedVersion = firstPatchedVersion
        self.url = url
    }
}

/// The result of looking up the advisories for one package version.
public struct PackageAdvisoryCheck: Identifiable, Sendable {

    public enum Result: Sendable {
        /// The lookup succeeded. Empty means no known advisories.
        case advisories([PackageAdvisory])
        /// The lookup failed, e.g. because of the GitHub rate limit.
        case failed(String)
    }

    public var id: String { package.name }

    public let package: BootstrappPackage

    public let result: Result

    /// The advisories found, or an empty array if there are none or the lookup failed.
    public var advisories: [PackageAdvisory] {
        if case .advisories(let advisories) = result {
            return advisories
        }
        return []
    }

    /// The highest severity of the advisories, or `nil` if there are none.
    public var highestSeverity: PackageAdvisory.Severity? {
        advisories.map(\.severity).max()
    }
}

/// Looks up known security advisories for Swift package versions in the GitHub
/// Advisory Database (`https://api.github.com/advisories`).
///
/// No GitHub account is needed, but unauthenticated requests are limited to 60
/// an hour, so pass a token if you check many packages. The database names Swift
/// packages by their repository URL without the scheme, e.g.
/// `github.com/sparkle-project/Sparkle`, so packages on any git host can be
/// checked, though most advisories are for packages on GitHub.
public struct PackageAdvisoryChecker: Sendable {

    public enum Error: Swift.Error, LocalizedError {
        case invalidRepositoryURL(String)
        case rateLimited(resetDate: Date?)
        case badResponse(Int)
        case invalidResponse

        public var errorDescription: String? {
            switch self {
            case .invalidRepositoryURL(let url):
                return "Invalid repository URL: \(url)"
            case .rateLimited(let resetDate):
                if let resetDate {
                    let time = resetDate.formatted(date: .omitted, time: .shortened)
                    return "GitHub's limit of 60 advisory lookups an hour was reached. Try again after \(time)."
                }
                return "GitHub's limit of 60 advisory lookups an hour was reached. Try again later."
            case .badResponse(let statusCode):
                return "The GitHub advisory database responded with HTTP status \(statusCode)."
            case .invalidResponse:
                return "The GitHub advisory database sent a response that could not be read."
            }
        }
    }

    private let session: URLSession
    private let token: String?

    /// - Parameters:
    ///   - token: An optional GitHub token, which raises the rate limit.
    public init(session: URLSession = .shared, token: String? = nil) {
        self.session = session
        self.token = token
    }

    /// Checks all packages concurrently. The result is in the same order as `packages`.
    public func check(_ packages: [BootstrappPackage]) async -> [PackageAdvisoryCheck] {
        await withTaskGroup(of: (Int, PackageAdvisoryCheck).self) { group in
            for (index, package) in packages.enumerated() {
                group.addTask {
                    (index, await check(package))
                }
            }
            var checks = [PackageAdvisoryCheck?](repeating: nil, count: packages.count)
            for await (index, check) in group {
                checks[index] = check
            }
            return checks.compactMap { $0 }
        }
    }

    /// Checks a single package.
    public func check(_ package: BootstrappPackage) async -> PackageAdvisoryCheck {
        do {
            let advisories = try await advisories(affectingVersion: package.version, ofRepository: package.url)
            return PackageAdvisoryCheck(package: package, result: .advisories(advisories))
        } catch {
            return PackageAdvisoryCheck(package: package, result: .failed(error.localizedDescription))
        }
    }

    /// Returns the advisories that affect `version` of the package at `repositoryURL`,
    /// most severe first.
    public func advisories(affectingVersion version: String,
                           ofRepository repositoryURL: String) async throws -> [PackageAdvisory] {
        let name = try Self.packageName(forRepositoryURL: repositoryURL)
        var components = URLComponents(string: "https://api.github.com/advisories")!
        components.queryItems = [
            URLQueryItem(name: "ecosystem", value: "swift"),
            URLQueryItem(name: "affects", value: "\(name)@\(version)"),
            URLQueryItem(name: "per_page", value: "100")
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("BootstrappKit", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 30

        let (data, response) = try await session.data(for: request)
        if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
            let remaining = httpResponse.value(forHTTPHeaderField: "X-RateLimit-Remaining")
            if httpResponse.statusCode == 429 || (httpResponse.statusCode == 403 && remaining == "0") {
                let reset = httpResponse.value(forHTTPHeaderField: "X-RateLimit-Reset")
                    .flatMap(TimeInterval.init)
                    .map(Date.init(timeIntervalSince1970:))
                throw Error.rateLimited(resetDate: reset)
            }
            throw Error.badResponse(httpResponse.statusCode)
        }
        return try Self.advisories(inResponse: data, packageName: name)
    }

    // MARK: - Helpers

    /// The name the advisory database uses for a Swift package: its repository
    /// URL without scheme, `www.`, `.git` or a trailing slash.
    static func packageName(forRepositoryURL repositoryURL: String) throws -> String {
        let trimmed = repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), var host = url.host, !host.isEmpty else {
            throw Error.invalidRepositoryURL(repositoryURL)
        }
        if host.lowercased().hasPrefix("www.") {
            host.removeFirst(4)
        }
        var path = url.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if path.lowercased().hasSuffix(".git") {
            path.removeLast(4)
        }
        guard path.count > 1 else {
            throw Error.invalidRepositoryURL(repositoryURL)
        }
        return host.lowercased() + path
    }

    /// Parses the advisory API's response. For each advisory, the affected version
    /// range and fix are taken from the entry for `packageName`.
    static func advisories(inResponse data: Data, packageName: String) throws -> [PackageAdvisory] {
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw Error.invalidResponse
        }
        let advisories = items.compactMap { item -> PackageAdvisory? in
            guard let identifier = item["ghsa_id"] as? String else {
                return nil
            }
            let vulnerabilities = item["vulnerabilities"] as? [[String: Any]] ?? []
            let vulnerability = vulnerabilities.first { vulnerability in
                let package = vulnerability["package"] as? [String: Any]
                let name = package?["name"] as? String
                return name?.caseInsensitiveCompare(packageName) == .orderedSame
            }
            let patched = vulnerability?["first_patched_version"]
            let firstPatchedVersion = (patched as? String)
                ?? ((patched as? [String: Any])?["identifier"] as? String)
            return PackageAdvisory(
                identifier: identifier,
                cve: item["cve_id"] as? String,
                summary: (item["summary"] as? String) ?? identifier,
                severity: PackageAdvisory.Severity(rawValue: (item["severity"] as? String) ?? "") ?? .unknown,
                vulnerableVersionRange: vulnerability?["vulnerable_version_range"] as? String,
                firstPatchedVersion: firstPatchedVersion,
                url: (item["html_url"] as? String).flatMap(URL.init(string:)))
        }
        return advisories.sorted {
            ($0.severity, $1.identifier) > ($1.severity, $0.identifier)
        }
    }
}
