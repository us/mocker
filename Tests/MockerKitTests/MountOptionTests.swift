import Foundation
import Testing
@testable import MockerKit

@Suite("run --mount")
struct MountOptionTests {
    @Test("gives the same mount as -v and --tmpfs", arguments: [
        ("type=bind,source=/tmp,target=/b", MountOption.volume(VolumeMount(source: "/tmp", destination: "/b"))),
        ("type=bind,src=/tmp,dst=/b,ro", .volume(VolumeMount(source: "/tmp", destination: "/b", readOnly: true))),
        ("type=volume,source=data,destination=/b,readonly=true",
         .volume(VolumeMount(source: "data", destination: "/b", readOnly: true))),
        ("source=data,target=/b,readonly=false,consistency=cached",
         .volume(VolumeMount(source: "data", destination: "/b"))),
        ("type=tmpfs,target=/b", .tmpfs("/b")),
    ])
    func mounts(_ value: String, _ expected: MountOption) throws {
        #expect(try MountOption.parse(value) == expected)
    }

    @Test("a mount that cannot be made is an error", arguments: [
        "type=bind,source=/does/not/exist,target=/b", "type=bind,target=/b", "type=bind,source=/tmp",
        "type=bind,source=/tmp,target=b", "type=volume,target=/b", "type=volume,source=/tmp,target=/b",
        "type=tmpfs,target=/b,tmpfs-size=1m", "type=npipe,source=/tmp,target=/b", "type=bind,source=/tmp,target=/b,",
        "type=bind,source=/tmp,target=/b:ro", "x",
    ])
    func refused(_ value: String) {
        #expect(throws: MockerError.self) { try MountOption.parse(value) }
    }
}
