import Foundation
import Testing
@testable import MockerKit

/// Commands that remove containers must not take one they were not asked for.
@Suite("Compose removal scope")
struct ComposeScopeTests {
    private func container(
        _ service: String, project: String = "shop", state: ContainerState = .running
    ) -> ContainerInfo {
        ContainerInfo(
            id: service, name: "\(project)-\(service)-1", image: "alpine", state: state, status: "", created: Date(),
            labels: ["com.mocker.compose.project": project, "com.mocker.compose.service": service])
    }

    @Test("restart leaves containers alone whose service is not in this file")
    func restart() {
        // `db` was started from another file of the same project.
        let running = [container("web"), container("db"), container("web2"), container("web", project: "other")]
        #expect(ComposeOrchestrator.restartTargets(running, services: ["web", "web2"], projectName: "shop").map(\.name)
            == ["shop-web-1", "shop-web2-1"])
        #expect(ComposeOrchestrator.restartTargets(running, services: ["web"], projectName: "shop").map(\.name)
            == ["shop-web-1"])
    }

    @Test("rm takes running containers only with --stop")
    func remove() {
        let all = [container("web"), container("job", state: .exited), container("old", state: .stopped)]
        #expect(ComposeOrchestrator.removable(all, stopFirst: false).map(\.id) == ["job", "old"])
        #expect(ComposeOrchestrator.removable(all, stopFirst: true).map(\.id) == ["web", "job", "old"])
    }
}
