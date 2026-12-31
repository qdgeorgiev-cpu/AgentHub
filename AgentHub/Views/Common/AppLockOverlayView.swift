import SwiftUI

struct AppLockOverlayView: View {
    @ObservedObject var lockManager: AppLockManager

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            if lockManager.isLocked {
                VStack(spacing: 20) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(Color.accentColor)

                    Text("AgentHub 已锁定")
                        .font(.title2.weight(.bold))

                    Text("请通过\(lockManager.biometricDisplayName)解锁以继续使用")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    if let error = lockManager.authErrorMessage {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }

                    Button {
                        Task {
                            await lockManager.authenticate()
                        }
                    } label: {
                        Label("使用\(lockManager.biometricDisplayName)解锁", systemImage: "faceid")
                            .font(.headline)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(lockManager.isAuthenticating)
                }
                .padding(32)
            }
        }
    }
}
