import Foundation
import Containerization
import Logging

public enum ContainerError: Error, CustomStringConvertible {
    case failedToStart(String)
    case failedToStop(String)
    case notRunning(String)
    case execFailed(String)
    case notImplemented(String)
    case configurationError(String)

    public var description: String {
        switch self {
        case .failedToStart(let msg):
            return "Failed to start container: \(msg)"
        case .failedToStop(let msg):
            return "Failed to stop container: \(msg)"
        case .notRunning(let id):
            return "Container is not running: \(id)"
        case .execFailed(let msg):
            return "Failed to execute command: \(msg)"
        case .notImplemented(let msg):
            return "Not yet implemented: \(msg)"
        case .configurationError(let msg):
            return "Configuration error: \(msg)"
        }
    }
}

/// Wrapper around ContainerManager for managing container lifecycle
public actor ContainerRuntime {
    public let id: String
    public let name: String
    private let logger: Logger
    private var containerManager: ContainerManager
    private var container: LinuxContainer?
    private var isRunning = false
    private var imageReference: String?
    private let stdoutBuffer = LogBuffer()
    private let stderrBuffer = LogBuffer()

    public init(
        id: String,
        name: String,
        containerManager: ContainerManager,
        logger: Logger
    ) {
        self.id = id
        self.name = name
        self.containerManager = containerManager
        self.logger = logger
    }

    /// Create and start container with given image reference and configuration
    public func start(
        imageReference: String,
        rootfsSizeInBytes: UInt64 = 2048 * 1024 * 1024, // 2GB default
        readOnly: Bool = false,
        configuration: LinuxContainer.Configuration
    ) async throws {
        logger.info("Creating container", metadata: [
            "container": "\(name)",
            "image": "\(imageReference)"
        ])

        self.imageReference = imageReference

        // Capture log buffers outside the closure to avoid actor isolation issues
        let stdoutWriter = BufferedWriter(buffer: stdoutBuffer)
        let stderrWriter = BufferedWriter(buffer: stderrBuffer)

        // Create container with configuration closure
        // Note: containerManager.create() is mutating, so we need to use a local var
        var manager = self.containerManager
        let container = try await manager.create(
            id,
            reference: imageReference,
            rootfsSizeInBytes: rootfsSizeInBytes,
            readOnly: readOnly
        ) { config in
            Self.mergeComposeOverrides(configuration, into: &config)

            // Capture stdout/stderr for log streaming
            config.process.stdout = stdoutWriter
            config.process.stderr = stderrWriter
        }

        logger.info("Container created, starting VM", metadata: ["container": "\(name)"])

        // Create VM resources
        try await container.create()

        // Start container process
        try await container.start()

        // Store references
        self.containerManager = manager
        self.container = container
        self.isRunning = true

        logger.info("Container started", metadata: ["container": "\(name)"])
    }

    static func mergeComposeOverrides(
        _ overrides: LinuxContainer.Configuration,
        into config: inout LinuxContainer.Configuration
    ) {
        let defaultConfiguration = LinuxContainer.Configuration()

        // Only apply explicit overrides from compose config; preserve image defaults.
        if overrides.cpus != defaultConfiguration.cpus {
            config.cpus = overrides.cpus
        }
        if overrides.memoryInBytes != defaultConfiguration.memoryInBytes {
            config.memoryInBytes = overrides.memoryInBytes
        }
        if overrides.hostname != defaultConfiguration.hostname {
            config.hostname = overrides.hostname
        }

        if overrides.process.arguments != defaultConfiguration.process.arguments {
            config.process.arguments = overrides.process.arguments
        }
        if overrides.process.environmentVariables != defaultConfiguration.process.environmentVariables {
            config.process.environmentVariables = overrides.process.environmentVariables
        }
        if overrides.process.workingDirectory != defaultConfiguration.process.workingDirectory {
            config.process.workingDirectory = overrides.process.workingDirectory
        }
        if overrides.process.terminal != defaultConfiguration.process.terminal {
            config.process.terminal = overrides.process.terminal
        }

        // Mounts (rootfs + binds/volumes)
        config.mounts = overrides.mounts

        // Networking/hosts overrides (if provided).
        if !overrides.interfaces.isEmpty {
            config.interfaces = overrides.interfaces
        }
        if let dns = overrides.dns {
            config.dns = dns
        }
        if let hosts = overrides.hosts {
            config.hosts = hosts
        }

        if let bootLog = overrides.bootLog {
            config.bootLog = bootLog
        }
    }

    /// Stop the container gracefully
    public func stop(timeout: Duration = .seconds(10)) async throws {
        guard let container = self.container else {
            logger.warning("Container not running", metadata: ["container": "\(name)"])
            return
        }

        logger.info("Stopping container", metadata: ["container": "\(name)"])

        do {
            if timeout <= .zero {
                try await container.stop()
            } else {
                let timeoutDescription = "\(timeout)"
                let containerName = name
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask {
                        try await container.stop()
                    }
                    group.addTask {
                        try await Task.sleep(for: timeout)
                        throw ContainerError.failedToStop(
                            "Timed out after \(timeoutDescription) while stopping \(containerName)"
                        )
                    }

                    _ = try await group.next()
                    group.cancelAll()
                }
            }

            self.isRunning = false
            self.container = nil

            // Close log buffers
            await stdoutBuffer.close()
            await stderrBuffer.close()

            logger.info("Container stopped", metadata: ["container": "\(name)"])
        } catch {
            logger.error("Failed to stop container", metadata: [
                "container": "\(name)",
                "error": "\(error)"
            ])
            throw ContainerError.failedToStop(error.localizedDescription)
        }
    }

    /// Delete the container and clean up resources
    public func delete() async throws {
        // Stop if running
        if isRunning {
            try await stop()
        }

        // Delete container from manager
        do {
            var manager = self.containerManager
            try manager.delete(id)
            self.containerManager = manager
            logger.info("Container deleted", metadata: ["container": "\(name)"])
        } catch {
            logger.error("Failed to delete container", metadata: [
                "container": "\(name)",
                "error": "\(error)"
            ])
            throw ContainerError.failedToStop(error.localizedDescription)
        }
    }

    /// Wait for container to exit and return exit code
    public func wait() async throws -> Int32 {
        guard let container = self.container else {
            throw ContainerError.notRunning(id)
        }

        let exitStatus = try await container.wait()
        isRunning = false
        return exitStatus.exitCode
    }

    /// Get container running state
    public func getIsRunning() -> Bool {
        return isRunning
    }

    /// Execute command in running container
    public func exec(
        command: [String],
        environment: [String: String] = [:]
    ) async throws -> Int32 {
        guard let container = self.container else {
            throw ContainerError.notRunning(id)
        }

        logger.debug("Executing command in container", metadata: [
            "container": "\(name)",
            "command": "\(command.joined(separator: " "))"
        ])

        // Execute command in running container
        let execID = UUID().uuidString
        let process = try await container.exec(execID) { config in
            config.arguments = command
            config.environmentVariables = environment.map { "\($0.key)=\($0.value)" }
        }

        let exitStatus = try await process.wait()

        logger.debug("Command completed", metadata: [
            "container": "\(name)",
            "exitCode": "\(exitStatus.exitCode)"
        ])

        return exitStatus.exitCode
    }

    /// Stream logs from container
    /// Returns an AsyncStream that yields log lines from stdout and stderr
    public func logs(
        includeStderr: Bool = true,
        tail: Int? = nil,
        follow: Bool = true
    ) async -> AsyncStream<String> {
        // Merge stdout and stderr streams
        return AsyncStream { continuation in
            Task {
                await withTaskGroup(of: Void.self) { group in
                    // Stream stdout
                    group.addTask {
                        for await line in await self.stdoutBuffer.stream(tail: tail, follow: follow) {
                            continuation.yield(line)
                        }
                    }

                    // Stream stderr if requested
                    if includeStderr {
                        group.addTask {
                            for await line in await self.stderrBuffer.stream(tail: tail, follow: follow) {
                                continuation.yield(line)
                            }
                        }
                    }

                    await group.waitForAll()
                    continuation.finish()
                }
            }
        }
    }
}
