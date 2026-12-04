import Foundation
import XCTest
import Logging
@testable import CompoteCore

final class StateManagerProjectStateTests: XCTestCase {
    func testProjectStateRequiresAllTopLevelCollections() throws {
        let json = """
        {
          "containers": {
            "demo_web_1": {
              "id": "demo_web_1",
              "name": "web",
              "imageReference": "docker.io/library/nginx:latest",
              "serviceName": "web",
              "replicaIndex": 1,
              "createdAt": "2026-01-01T00:00:00Z"
            }
          },
          "networks": {},
          "volumes": {}
        }
        """

        let data = Data(json.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        XCTAssertThrowsError(try decoder.decode(StateManager.ProjectState.self, from: data))
    }

    func testProjectStateRejectsEmptyObject() throws {
        let json = "{}"

        let data = Data(json.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        XCTAssertThrowsError(try decoder.decode(StateManager.ProjectState.self, from: data))
    }

    func testContainerInfoRequiresRunningFlag() throws {
        let json = """
        {
          "id": "demo_web_1",
          "name": "web",
          "imageReference": "docker.io/library/nginx:latest",
          "serviceName": "web",
          "replicaIndex": 1,
          "createdAt": "2026-01-01T00:00:00Z"
        }
        """

        let data = Data(json.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        XCTAssertThrowsError(try decoder.decode(StateManager.ContainerInfo.self, from: data))
    }

    func testContainerInfoDecodesStrictSchema() throws {
        let json = """
        {
          "id": "demo_web_1",
          "name": "web",
          "imageReference": "docker.io/library/nginx:latest",
          "serviceName": "web",
          "replicaIndex": 1,
          "isRunning": true,
          "createdAt": "2026-01-01T00:00:00Z"
        }
        """

        let data = Data(json.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let info = try decoder.decode(StateManager.ContainerInfo.self, from: data)
        XCTAssertEqual(info.isRunning, true)
        XCTAssertEqual(info.serviceName, "web")
        XCTAssertEqual(info.replicaIndex, 1)
    }

    func testLoadClearsIncompatibleStateFile() async throws {
        let projectName = "state-cutover-\(UUID().uuidString)"
        var logger = Logger(label: "compote.tests.state")
        logger.logLevel = .critical
        let stateManager = try StateManager(projectName: projectName, logger: logger)

        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!
        let stateFile = appSupport
            .appendingPathComponent("compote")
            .appendingPathComponent("state")
            .appendingPathComponent("\(projectName).json")

        let legacyJSON = """
        {
          "containers": {
            "web": {
              "id": "demo_web_1",
              "name": "web",
              "imageReference": "docker.io/library/nginx:latest",
              "serviceName": "web",
              "replicaIndex": 1,
              "createdAt": "2026-01-01T00:00:00Z"
            }
          },
          "networks": {},
          "volumes": {},
          "portForwards": {}
        }
        """
        try Data(legacyJSON.utf8).write(to: stateFile, options: .atomic)

        let loaded = try await stateManager.load()
        XCTAssertNil(loaded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateFile.path))
    }
}
