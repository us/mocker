import Foundation
import MockerKit

/// A `--filter key=value` whose key the command knows how to evaluate.
///
/// Docker rejects a key it does not know (`invalid filter 'foo'`). Ignoring it instead
/// returned the unfiltered list, which turned `images -f dangling=true` into "every
/// image" and the usual cleanup `rmi $(images -qf dangling=true)` into "delete everything".
struct ListFilter {
    let key: String
    let value: String

    static func parse(_ raw: [String], supported: Set<String>) throws -> [ListFilter] {
        try raw.map { filter in
            let parts = filter.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else {
                throw MockerError.operationFailed("bad format of filter (expected name=value): \(filter)")
            }
            guard supported.contains(String(parts[0])) else {
                throw MockerError.operationFailed("invalid filter '\(parts[0])'")
            }
            return ListFilter(key: String(parts[0]), value: String(parts[1]))
        }
    }

    /// The values under each key. In Docker several of one key widen the list (any may match),
    /// except labels (all must), and different keys narrow it.
    static func grouped(_ raw: [String], supported: Set<String>) throws -> [String: [String]] {
        Dictionary(grouping: try parse(raw, supported: supported), by: \.key).mapValues { $0.map(\.value) }
    }

    /// A name filter is a regular expression in Docker, and may start with the `/` it puts before
    /// names. Any other is never tried on that form: `^[^p]` would then match every name.
    static func name(_ name: String, matches value: String) -> Bool {
        let shown = value.hasPrefix("/") || value.hasPrefix("^/") ? "/" + name : name
        return name == value || shown.range(of: value, options: .regularExpression) != nil
    }

    /// `key` or `key=value`.
    static func labels(_ labels: [String: String], match value: String) -> Bool {
        let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
        return parts.count == 2 ? labels[parts[0]] == parts[1] : labels[value] != nil
    }
}
