import Foundation

/// `--format` of the list commands: a Go template, `json`, or `table` and a template.
enum ListFormat {
    /// - Parameters:
    ///   - records: the fields of each line, under the names Docker gives them.
    ///   - headings: every field a template may name, with its column heading.
    /// - Throws: `GoTemplateError` for a field or an action that is not known, also when the
    ///   list is empty.
    static func lines(_ format: String, records: [[String: String]], headings: [String: String]) throws -> [String] {
        let isTable = format.hasPrefix("table")
        let template = (isTable ? format.dropFirst(5).trimmingCharacters(in: .whitespaces) : format)
            .replacingOccurrences(of: "\\t", with: "\t")
            .replacingOccurrences(of: "\\n", with: "\n")
        let line = { (fields: [String: String]) throws -> String in
            try GoTemplate.render(template == "json" ? "{{json .}}" : template, object: fields, onlyKnown: true)
        }
        let heading = try line(headings)
        let lines = try records.map(line)
        guard isTable else { return lines }
        return TableFormatter.lines(
            headers: heading.components(separatedBy: "\t"), rows: lines.map { $0.components(separatedBy: "\t") })
    }
}
