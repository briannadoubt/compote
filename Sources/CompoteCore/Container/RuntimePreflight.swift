import Foundation
#if canImport(Security)
import Security
#endif

public enum RuntimePreflightError: Error, CustomStringConvertible {
    case virtualizationEntitlementMissing(String)
    case hypervisorEntitlementMissing(String)

    public var description: String {
        switch self {
        case .virtualizationEntitlementMissing(let executable):
            return """
            Missing required virtualization entitlement: com.apple.security.virtualization

            This binary cannot start Linux VMs required by Compote.

            Executable:
              \(executable)

            Verify entitlements:
              codesign -d --entitlements :- "\(executable)"

            Use a properly signed binary that includes virtualization entitlements before running:
              compote up
            """
        case .hypervisorEntitlementMissing(let executable):
            return """
            Missing required hypervisor entitlement: com.apple.security.hypervisor

            This binary cannot start Linux VMs required by Compote.

            Executable:
              \(executable)

            Verify entitlements:
              codesign -d --entitlements :- "\(executable)"

            Use a properly signed binary that includes the hypervisor entitlement before running:
              compote up
            """
        }
    }
}

public enum RuntimePreflight {
    public static func ensureVirtualizationEntitlement() throws {
        let exe = executablePath()
        guard hasEntitlement("com.apple.security.virtualization") else {
            throw RuntimePreflightError.virtualizationEntitlementMissing(exe)
        }
        guard hasEntitlement("com.apple.security.hypervisor") else {
            throw RuntimePreflightError.hypervisorEntitlementMissing(exe)
        }
    }

    public static func hasVirtualizationEntitlement() -> Bool {
        hasEntitlement("com.apple.security.virtualization")
    }

    private static func hasEntitlement(_ name: String) -> Bool {
        #if canImport(Security)
        guard let task = SecTaskCreateFromSelf(nil) else {
            return false
        }
        let key = name as CFString
        let value = SecTaskCopyValueForEntitlement(task, key, nil)
        if let boolValue = value as? Bool {
            return boolValue
        }
        if let numberValue = value as? NSNumber {
            return numberValue.boolValue
        }
        return false
        #else
        return false
        #endif
    }

    public static func executablePath() -> String {
        ProcessInfo.processInfo.arguments.first ?? "compote"
    }
}
