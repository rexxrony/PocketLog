import SwiftUI

/// Clean Apple-native About window displaying version and developer credit.
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    var body: some View {
        VStack(spacing: 16) {
            AdaptiveAppIconView(size: 84)
                .shadow(color: Color.black.opacity(0.18), radius: 12, y: 5)
                .padding(.top, 8)

            VStack(spacing: 4) {
                Text("PocketLog")
                    .font(.system(size: 22, weight: .bold))
                Text("Version \(appVersion) (\(buildNumber))")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Text("Fast, full-quality D-Log and D-Log 2 batch video conversion.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)

            Divider()
                .padding(.horizontal, 12)

            VStack(spacing: 4) {
                Text("Developed by: Rex Rony Jacob")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("© 2026 Rex Rony Jacob")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }

            Button("Close") {
                dismiss()
            }
            .buttonStyle(UncensoredPillButtonStyle(.primary, compact: false))
            .keyboardShortcut(.defaultAction)
            .padding(.top, 2)
        }
        .padding(24)
        .frame(width: 380)
        .background(DotMatrixCanvas())
        .overlay(Rectangle().strokeBorder(DesignTokens.border, lineWidth: 1))
    }
}
