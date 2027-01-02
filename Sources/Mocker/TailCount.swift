import ArgumentParser

/// `--tail`: a number of lines. `all`, and a number below zero as in Docker, mean every line.
struct TailCount: ExpressibleByArgument, Equatable {
    let lines: Int?

    init?(argument: String) {
        if argument == "all" {
            lines = nil
        } else if let number = Int(argument) {
            lines = number < 0 ? nil : number
        } else {
            return nil
        }
    }
}
