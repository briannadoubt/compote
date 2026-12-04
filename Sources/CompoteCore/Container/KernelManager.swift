import Foundation
import Containerization
import ContainerizationOCI
import Logging

public enum KernelError: Error, CustomStringConvertible {
    case kernelNotFound
    case initfsNotFound
    case downloadFailed(String)
    case invalidPlatform

    public var description: String {
        switch self {
        case .kernelNotFound:
            return """
            Linux kernel not found.

            Compote requires a Linux kernel to run containers. You can obtain one by:

            1. Using Homebrew (recommended):
               brew install container
               container system start
               # This installs and initializes Apple's container runtime artifacts

            2. Building from source:
               git clone https://github.com/apple/containerization.git
               cd containerization/kernel
               make
               # Then copy the built kernel to /usr/local/share/containerization/kernel/

            3. Using an existing kernel:
               Place your Linux kernel at one of these locations:
               - /usr/share/containerization/kernel/vmlinuz
               - /opt/homebrew/share/containerization/kernel/vmlinuz
               - /usr/local/share/containerization/kernel/vmlinuz
               - ~/Library/Application Support/compote/kernel/vmlinuz-arm64

            For more information, visit: https://github.com/apple/containerization
            """
        case .initfsNotFound:
            return "Init filesystem not found."
        case .downloadFailed(let msg):
            return "Failed to download kernel/initfs: \(msg)"
        case .invalidPlatform:
            return "Unsupported platform. Compote requires ARM64 (Apple Silicon) or x86_64 (Intel Mac)."
        }
    }
}

/// Manages Linux kernel and initfs for VM boot
public actor KernelManager {
    private let kernelDir: URL
    private let logger: Logger
    private var cachedKernel: Kernel?

    public init(logger: Logger) throws {
        self.logger = logger

        // Store kernel in ~/Library/Application Support/compote/kernel
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!

        self.kernelDir = appSupport
            .appendingPathComponent("compote")
            .appendingPathComponent("kernel")

        // Create kernel directory
        try FileManager.default.createDirectory(
            at: kernelDir,
            withIntermediateDirectories: true
        )
    }

    /// Get kernel configuration for VM boot
    public func getKernel() async throws -> Kernel {
        if let cached = cachedKernel {
            return cached
        }

        // Determine platform
        #if arch(arm64)
        let platform = SystemPlatform.linuxArm
        let kernelFilename = "vmlinuz-arm64"
        #elseif arch(x86_64)
        let platform = SystemPlatform.linuxAmd
        let kernelFilename = "vmlinuz-x86_64"
        #else
        throw KernelError.invalidPlatform
        #endif

        let kernelPath = kernelDir.appendingPathComponent(kernelFilename)

        if let overridePath = ProcessInfo.processInfo.environment["COMPOTE_KERNEL_PATH"], !overridePath.isEmpty,
           FileManager.default.fileExists(atPath: overridePath) {
            logger.info("Using kernel override", metadata: ["path": "\(overridePath)"])
            let kernel = Kernel(
                path: URL(fileURLWithPath: overridePath),
                platform: platform,
                commandline: Kernel.CommandLine(
                    kernelArgs: ["console=hvc0", "tsc=reliable"],
                    initArgs: []
                )
            )
            cachedKernel = kernel
            return kernel
        }

        // Prefer kernels installed by Apple's container runtime to reduce
        // host/guest protocol mismatches with the selected vminit reference.
        var possiblePaths = [
            "/usr/share/containerization/kernel/vmlinuz",
            "/opt/homebrew/share/containerization/kernel/vmlinuz",
            "/usr/local/share/containerization/kernel/vmlinuz"
        ]

        for cellarRoot in ["/opt/homebrew/Cellar/containerization", "/usr/local/Cellar/containerization"] {
            guard let versions = try? FileManager.default.contentsOfDirectory(atPath: cellarRoot) else { continue }
            for version in versions.sorted(by: >) {
                possiblePaths.append("\(cellarRoot)/\(version)/share/containerization/kernel/vmlinuz")
            }
        }

        possiblePaths.append(contentsOf: [
            // Additional compatibility/custom paths
            "/opt/kata/share/kata-containers/vmlinuz.container",
            "/usr/share/kata-containers/vmlinuz.container",
            "/usr/local/share/linux-kernel/vmlinuz",
            kernelPath.path
        ])

        for path in possiblePaths where FileManager.default.fileExists(atPath: path) {
            logger.info("Kernel loaded", metadata: ["path": "\(path)"])
            let kernel = Kernel(
                path: URL(fileURLWithPath: path),
                platform: platform,
                commandline: Kernel.CommandLine(
                    kernelArgs: ["console=hvc0", "tsc=reliable"],
                    initArgs: []
                )
            )
            cachedKernel = kernel
            return kernel
        }

        logger.error("No Linux kernel found in any known location")
        throw KernelError.kernelNotFound

    }

    /// Get initfs reference for ContainerManager
    public nonisolated func getInitfsReference() -> String {
        if let override = ProcessInfo.processInfo.environment["COMPOTE_VMINIT_REF"], !override.isEmpty {
            return override
        }

        if let discovered = Self.discoverInstalledVminitReference() {
            return discovered
        }

        // Fallback to a fully-qualified reference (required by Containerization image parser).
        // Keep this aligned with the Containerization Swift package version we build against.
        // Mismatches can result in guest-agent protocol/schema incompatibilities.
        return "ghcr.io/apple/containerization/vminit:0.24.5"
    }

    nonisolated static func discoverInstalledVminitReference() -> String? {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!
        let statePath = appSupport
            .appendingPathComponent("com.apple.container")
            .appendingPathComponent("state.json")

        guard
            let data = try? Data(contentsOf: statePath),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }

        let refs = Array(json.keys)
        return latestVminitReference(from: refs)
    }

    nonisolated static func latestVminitReference(from imageReferences: [String]) -> String? {
        let prefix = "ghcr.io/apple/containerization/vminit:"
        let tagged = imageReferences.compactMap { ref -> (String, [Int])? in
            guard ref.hasPrefix(prefix) else { return nil }
            let version = String(ref.dropFirst(prefix.count))
            let components = version.split(separator: ".").compactMap { Int($0) }
            guard !components.isEmpty else { return nil }
            return (ref, components)
        }

        return tagged.max { lhs, rhs in
            let a = lhs.1
            let b = rhs.1
            let maxCount = max(a.count, b.count)
            for i in 0..<maxCount {
                let av = i < a.count ? a[i] : 0
                let bv = i < b.count ? b[i] : 0
                if av != bv {
                    return av < bv
                }
            }
            return false
        }?.0
    }

    /// Download or verify kernel is available
    public func ensureKernelAvailable() async throws {
        _ = try await getKernel()
    }

    /// Check if a kernel is available without throwing
    public func checkKernelAvailable() async -> Bool {
        do {
            _ = try await getKernel()
            return true
        } catch {
            return false
        }
    }

    /// Get helpful setup instructions
    public nonisolated func getSetupInstructions() -> String {
        return """
        Compote requires a Linux kernel to run containers.

        Quick Setup (Recommended):
        ---------------------------
        1. Install Apple's container CLI via Homebrew:

           brew install container

        2. Start the container runtime (downloads kernel artifacts if needed):

           container system start

        Manual Setup:
        -------------
        If you prefer to build from source:

        1. Clone the containerization repository:
           git clone https://github.com/apple/containerization.git
           cd containerization

        2. Build the kernel:
           cd kernel
           make

        3. Install the kernel:
           sudo mkdir -p /usr/local/share/containerization/kernel
           sudo cp build/vmlinuz /usr/local/share/containerization/kernel/

        Alternative:
        -----------
        Place a Linux kernel binary at:
        ~/Library/Application Support/compote/kernel/vmlinuz-arm64

        For more information:
        https://github.com/apple/containerization
        """
    }
}
