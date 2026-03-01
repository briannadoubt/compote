import Logging
import XCTest
@testable import CompoteCore

final class NetworkManagerTests: XCTestCase {
    func testDisconnectAllowsAddressReuse() async throws {
        let manager = NetworkManager(logger: Logger(label: "NetworkManagerTests"))
        try await manager.createNetwork(
            name: "test_default",
            gateway: "172.20.0.1"
        )

        let first = try await manager.connectContainer(
            containerID: "svc1",
            networkName: "test_default"
        )
        let second = try await manager.connectContainer(
            containerID: "svc2",
            networkName: "test_default"
        )

        XCTAssertNotEqual(first, second)

        await manager.disconnectContainer(
            containerID: "svc1",
            networkName: "test_default"
        )

        let reused = try await manager.connectContainer(
            containerID: "svc3",
            networkName: "test_default"
        )
        XCTAssertEqual(first, reused)
    }

    func testForceRemoveNetworkWithConnectedContainers() async throws {
        let manager = NetworkManager(logger: Logger(label: "NetworkManagerTests"))
        try await manager.createNetwork(name: "test_default")
        _ = try await manager.connectContainer(
            containerID: "svc1",
            networkName: "test_default"
        )

        try await manager.removeNetwork(name: "test_default", force: true)
        let removed = await manager.getNetwork(name: "test_default")
        XCTAssertNil(removed)
    }
}
