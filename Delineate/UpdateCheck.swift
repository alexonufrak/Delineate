import Foundation

/// A published version of Delineate.
nonisolated struct AppUpdate: Sendable, Equatable {
    /// Such as "1.2.0": the release's tag without its leading "v".
    var version: String
    /// The release's page on GitHub, which has the download and the steps to install it.
    var page: URL
}

/// Asks GitHub whether a newer version has been published.
///
/// Like the readiness check, this is advice. The app never downloads or installs anything by
/// itself: it says that a newer version exists and opens its page. A check that can't be made,
/// or whose answer can't be read, says nothing.
nonisolated enum UpdateCheck {
    /// The GitHub repository whose releases are the app's versions.
    static let repository = "alexonufrak/Delineate"
    /// How long to wait between unprompted checks.
    static let interval: TimeInterval = 24 * 60 * 60
    /// How long to wait before trying again after a check that got no answer.
    static let retryInterval: TimeInterval = 60 * 60

    /// The version of the copy that is running.
    static var runningVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: Reading the answer

    /// The release GitHub describes, or nil when the answer isn't a published version: an error
    /// such as a rate limit, a draft, a pre-release, or a tag that isn't a version number.
    static func release(in data: Data) -> AppUpdate? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String,
              object["draft"] as? Bool != true, object["prerelease"] as? Bool != true,
              let version = version(inTag: tag),
              // Built here from a tag that is known to be only digits, dots and a "v", so no
              // address from the answer is ever opened.
              let page = URL(string: "https://github.com/\(repository)/releases/tag/\(tag)")
        else { return nil }
        return AppUpdate(version: version, page: page)
    }

    /// "v1.2.0" or "1.2.0" gives "1.2.0". Anything that isn't dotted numbers gives nil.
    static func version(inTag tag: String) -> String? {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return numbers(in: version) == nil ? nil : version
    }

    /// The parts of a dotted version number, or nil if it isn't one.
    static func numbers(in version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(part) else { return nil }
            numbers.append(number)
        }
        return numbers.isEmpty ? nil : numbers
    }

    /// Whether `version` is later than `current`. Missing parts count as zero, so 1.0 and 1.0.0
    /// are the same version. Something that isn't a version number is never newer.
    static func isNewer(_ version: String, than current: String) -> Bool {
        guard let new = numbers(in: version), let old = numbers(in: current) else { return false }
        for index in 0..<max(new.count, old.count) {
            let newPart = index < new.count ? new[index] : 0
            let oldPart = index < old.count ? old[index] : 0
            if newPart != oldPart { return newPart > oldPart }
        }
        return false
    }

    // MARK: Asking GitHub

    /// The newest published version, or nil if GitHub couldn't be reached or didn't say.
    static func latest() async -> AppUpdate? {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // No cookies, cache or stored credentials: the request says nothing about this Mac
        // beyond what any web request does.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return release(in: data)
    }
}
