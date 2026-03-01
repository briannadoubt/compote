import XCTest
import Containerization
@testable import CompoteCore

final class ContainerRuntimeMergeTests: XCTestCase {
    func testDefaultOverridesPreserveImageProcessDefaults() {
        var base = LinuxContainer.Configuration()
        base.process.arguments = ["/docker-entrypoint.sh", "nginx", "-g", "daemon off;"]
        base.process.environmentVariables = [
            "PATH=\(LinuxProcessConfiguration.defaultPath)",
            "FOO=bar",
        ]
        base.process.workingDirectory = "/usr/share/nginx/html"

        let overrides = LinuxContainer.Configuration() // No explicit compose overrides
        ContainerRuntime.mergeComposeOverrides(overrides, into: &base)

        XCTAssertEqual(base.process.arguments, ["/docker-entrypoint.sh", "nginx", "-g", "daemon off;"])
        XCTAssertEqual(
            base.process.environmentVariables,
            ["PATH=\(LinuxProcessConfiguration.defaultPath)", "FOO=bar"]
        )
        XCTAssertEqual(base.process.workingDirectory, "/usr/share/nginx/html")
    }

    func testCommandOverridesReplaceImageArguments() {
        var base = LinuxContainer.Configuration()
        base.process.arguments = ["/docker-entrypoint.sh", "nginx", "-g", "daemon off;"]

        var overrides = LinuxContainer.Configuration()
        overrides.process.arguments = ["sleep", "600"]

        ContainerRuntime.mergeComposeOverrides(overrides, into: &base)

        XCTAssertEqual(base.process.arguments, ["sleep", "600"])
    }

    func testEnvironmentAndWorkingDirectoryOverridesApplyWhenExplicit() {
        var base = LinuxContainer.Configuration()
        base.process.environmentVariables = ["PATH=\(LinuxProcessConfiguration.defaultPath)", "FOO=bar"]
        base.process.workingDirectory = "/image-default"

        var overrides = LinuxContainer.Configuration()
        overrides.process.environmentVariables = ["PATH=\(LinuxProcessConfiguration.defaultPath)", "FOO=baz"]
        overrides.process.workingDirectory = "/workspace"

        ContainerRuntime.mergeComposeOverrides(overrides, into: &base)

        XCTAssertEqual(base.process.environmentVariables, ["PATH=\(LinuxProcessConfiguration.defaultPath)", "FOO=baz"])
        XCTAssertEqual(base.process.workingDirectory, "/workspace")
    }
}
