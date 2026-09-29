import SwiftUI
import UIKit

enum Theme {
    static let green = Color(red: 0.06, green: 0.73, blue: 0.51)
    static let deep = Color(red: 0.02, green: 0.31, blue: 0.43)
    static let gradient = LinearGradient(colors: [green, deep], startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct Avatar: View {
    let name: String
    var size: CGFloat = 44

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
            .foregroundColor(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)))
    }

    private var colors: [Color] {
        let palettes: [[Color]] = [
            [.blue, .indigo], [.purple, .pink], [.orange, .red],
            [.teal, .blue], [Theme.green, Theme.deep], [.pink, .orange], [.indigo, .purple],
        ]
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palettes[sum % palettes.count]
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    var buttonTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(Theme.gradient)
                .frame(width: 96, height: 96)
                .background(Circle().fill(Theme.green.opacity(0.12)))
            Text(title).font(.title3.bold())
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            if let buttonTitle, let action {
                Button(action: action) {
                    Text(buttonTitle).bold().padding(.horizontal, 22).padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.green)
                .padding(.top, 4)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.gradient))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

extension TimeInterval {
    var callDuration: String {
        let s = Int(self)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }
}
