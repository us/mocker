import ArgumentParser
import Foundation

/// Run `body` for every name, as Docker does: one that fails prints its error and the rest
/// still get their turn. The command then ends with 1.
func forEachName(_ names: [String], _ body: (String) async throws -> Void) async throws {
    var failed = false
    for name in names {
        do {
            try await body(name)
        } catch {
            failed = true
            FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
        }
    }
    if failed { throw ExitCode.failure }
}
