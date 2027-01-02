import Foundation

/// Formats tabular output similar to Docker CLI.
enum TableFormatter {
    /// Print a formatted table with headers and rows.
    static func print(headers: [String], rows: [[String]]) {
        for line in lines(headers: headers, rows: rows) { Swift.print(line) }
    }

    static func lines(headers: [String], rows: [[String]]) -> [String] {
        guard !headers.isEmpty else { return [] }

        // Calculate column widths
        var widths = headers.map(\.count)
        for row in rows {
            for (i, cell) in row.enumerated() where i < widths.count {
                widths[i] = max(widths[i], cell.count)
            }
        }

        let headerLine = zip(headers, widths).map { header, width in
            header.uppercased().padding(toLength: width + 3, withPad: " ", startingAt: 0)
        }.joined()

        return [headerLine] + rows.map { row in
            zip(row, widths).map { cell, width in
                cell.padding(toLength: width + 3, withPad: " ", startingAt: 0)
            }.joined()
        }
    }

    /// Format a JSON-encodable value as pretty-printed JSON array (Docker inspect format).
    /// Wraps the single value in an array — identical output to `printJSONArray([value])`.
    ///
    /// - Parameter escapeSlashes: when `false`, emits `/` unescaped to match Docker's
    ///   image inspect output. Defaults to `true` to preserve existing behavior.
    static func printJSONArray<T: Encodable>(_ value: T, escapeSlashes: Bool = true) throws {
        try printJSONArray([value], escapeSlashes: escapeSlashes)
    }

    /// Format a collection of JSON-encodable values as one pretty-printed JSON array.
    /// Preserves input order. Required for multi-ref inspect to emit one `[…]` array.
    ///
    /// - Parameter escapeSlashes: when `false`, emits `/` unescaped to match Docker's
    ///   image inspect output. Defaults to `true` to preserve existing behavior.
    static func printJSONArray<T: Encodable>(_ values: [T], escapeSlashes: Bool = true) throws {
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.prettyPrinted, .sortedKeys]
        if !escapeSlashes { formatting.insert(.withoutEscapingSlashes) }
        encoder.outputFormatting = formatting
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(values)
        if let json = String(data: data, encoding: .utf8) {
            Swift.print(json)
        }
    }

    /// Format a JSON-encodable value as pretty-printed JSON object.
    static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        if let json = String(data: data, encoding: .utf8) {
            Swift.print(json)
        }
    }
}
