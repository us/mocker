import ArgumentParser
import Testing
@testable import Mocker
@testable import MockerKit

@Suite("Commands that take several names")
struct ForEachNameTests {
    @Test("One that fails does not keep the others from their turn, and the command fails")
    func continues() async throws {
        var done: [String] = []
        await #expect(throws: ExitCode.failure) {
            try await forEachName(["a", "gone", "b"]) { name in
                if name == "gone" { throw MockerError.containerNotFound(name) }
                done.append(name)
            }
        }
        #expect(done == ["a", "b"])

        try await forEachName(["a"]) { done.append($0) }
        #expect(done == ["a", "b", "a"])
    }

    @Test("Networks are listed by a name that the other network commands find")
    func networkIDs() {
        let network = NetworkInfo(id: "myproject_default", name: "myproject_default")
        #expect(NetworkList.row(network) == ["myproject_default", "myproject_default", "bridge", "local"])
    }
}
