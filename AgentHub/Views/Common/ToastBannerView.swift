import SwiftUI

struct ToastBannerView: View {
    let message: String
    var systemImage: String = "info.circle.fill"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
            Text(message)
                .font(.footnote.weight(.medium))
                .lineLimit(2)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.82))
        )
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
