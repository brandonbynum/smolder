import Foundation

/// Decides whether a release is newer than the app that's running.
enum UpdateRule {
    /// "v0.10.1" becomes [0, 10, 1]. Anything that isn't plain numbers is nil.
    static func numbers(_ version: String) -> [Int]? {
        let parts = (version.hasPrefix("v") ? String(version.dropFirst()) : version).split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { $0.allSatisfy { ("0"..."9").contains($0) } ? Int($0) : nil }
        return numbers.count == parts.count ? numbers : nil
    }

    static func isNewer(_ release: String, than current: String) -> Bool {
        guard var new = numbers(release), var old = numbers(current) else { return false }
        while new.count < old.count { new.append(0) }
        while old.count < new.count { old.append(0) }
        return old.lexicographicallyPrecedes(new)
    }

    /// The version in GitHub's answer for a repo's latest release, without the "v".
    static func version(fromRelease data: Data) -> String? {
        struct Release: Decodable { var tag_name: String }
        guard let tag = try? JSONDecoder().decode(Release.self, from: data).tag_name, numbers(tag) != nil else { return nil }
        return tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }
}
