import Foundation

/// The order the viewer gave Home's rows, and which they hid. Rows are named by stable keys, so a
/// row added in a later version finds its place without disturbing the viewer's order.
public enum HomeRows {
    /// The saved order with every key the app knows: unknown keys (rows since removed) leave, and
    /// a key not yet in the saved order goes in right after the row it follows in `defaults`
    /// (first, if nothing before it is there).
    public static func ordered(_ saved: [String], defaults: [String]) -> [String] {
        let known = Set(defaults)
        var order: [String] = []
        for key in saved where known.contains(key) && !order.contains(key) { order.append(key) }
        for (index, key) in defaults.enumerated() where !order.contains(key) {
            let anchor = defaults[..<index].last { order.contains($0) }
            let position = anchor.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            order.insert(key, at: position)
        }
        return order
    }
}
