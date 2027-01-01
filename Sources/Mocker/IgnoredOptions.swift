import Foundation

/// A command that accepts Docker options mocker does nothing with. They are accepted so that
/// scripts written for Docker run, but never in silence: a person would believe they worked.
protocol IgnoresOptions {
    /// The given options that have no effect.
    var ignoredOptions: [String] { get }
}

extension IgnoresOptions {
    func warnAboutIgnoredOptions() {
        let names = ignoredOptions
        guard !names.isEmpty else { return }
        FileHandle.standardError.write(Data(
            "WARNING: options without effect in mocker (ignored): \(names.joined(separator: ", "))\n".utf8))
    }
}
