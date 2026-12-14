import Foundation

/// Release versions as GitHub tags them ("v0.2", "0.2.1"), compared number by number.
public enum AppVersion {
    /// The numbers in a version, without a leading "v" or anything after a dash ("0.2-beta").
    public static func parts(_ version: String) -> [Int] {
        var text = version.trimmingCharacters(in: .whitespaces)
        if text.first == "v" || text.first == "V" { text.removeFirst() }
        let core = text.split(separator: "-", maxSplits: 1).first.map(String.init) ?? text
        return core.split(separator: ".").map { Int($0) ?? 0 }
    }

    /// Whether `candidate` comes after `current`; missing numbers count as zero, so 0.2 = 0.2.0.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = parts(candidate), b = parts(current)
        guard !a.isEmpty else { return false }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }
}
