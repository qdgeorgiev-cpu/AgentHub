import Foundation
import LocalAuthentication

@MainActor
final class AppLockManager: ObservableObject {
    private static let enabledKey = "agenthub.applock.enabled"

    @Published var isAppLockEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isAppLockEnabled, forKey: Self.enabledKey)
            if !isAppLockEnabled {
                isLocked = false
            }
        }
    }

    @Published var isLocked: Bool = false
    @Published var isPrivacyBlurred: Bool = false
    @Published var authErrorMessage: String?
    @Published private(set) var isAuthenticating: Bool = false

    init() {
        let enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        self.isAppLockEnabled = enabled
        self.isLocked = enabled
    }

    var biometricDisplayName: String {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .faceID:
            return "面容 ID"
        case .touchID:
            return "触控 ID"
        default:
            return "设备密码"
        }
    }

    func handleScenePhaseChange(isActive: Bool, isBackground: Bool) {
        if isBackground {
            isPrivacyBlurred = isAppLockEnabled
            if isAppLockEnabled {
                isLocked = true
            }
        } else if isActive {
            isPrivacyBlurred = false
            if isAppLockEnabled && isLocked {
                Task {
                    await authenticate()
                }
            }
        } else {
            // inactive (App Switcher)
            isPrivacyBlurred = isAppLockEnabled
        }
    }

    func authenticate() async {
        guard isAppLockEnabled else {
            isLocked = false
            return
        }
        guard !isAuthenticating else { return }

        isAuthenticating = true
        authErrorMessage = nil
        defer { isAuthenticating = false }

        let context = LAContext()
        context.localizedCancelTitle = "取消"
        var error: NSError?

        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
            ? .deviceOwnerAuthentication
            : .deviceOwnerAuthenticationWithBiometrics

        guard context.canEvaluatePolicy(policy, error: &error) else {
            authErrorMessage = error?.localizedDescription ?? "当前设备未启用生物识别或密码，已自动解锁。"
            isLocked = false
            return
        }

        do {
            let success = try await context.evaluatePolicy(
                policy,
                localizedReason: "验证身份以解锁 AgentHub"
            )
            if success {
                isLocked = false
                HapticFeedback.success()
            }
        } catch {
            authErrorMessage = error.localizedDescription
        }
    }
}
