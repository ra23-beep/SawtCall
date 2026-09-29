import SwiftUI

struct CallView: View {
    @EnvironmentObject var call: CallManager

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.05, green: 0.12, blue: 0.2), Color(red: 0.02, green: 0.35, blue: 0.3)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 18) {
                Spacer().frame(height: 40)
                Avatar(name: call.peerID, size: 110)
                Text(call.peerID)
                    .font(.largeTitle.bold())
                Text(status)
                    .font(.title3)
                    .foregroundColor(.white.opacity(0.8))

                if !call.safetyCode.isEmpty {
                    VStack(spacing: 6) {
                        Label("مشفّرة من طرف لطرف", systemImage: "lock.fill")
                            .font(.subheadline.bold())
                        Text(call.safetyCode)
                            .font(.system(.title2, design: .monospaced).bold())
                            .environment(\.layoutDirection, .leftToRight)
                        Text("قارنوا الرمز بينكم، لازم يكون نفسه عند الاثنين")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.7))
                    }
                    .padding()
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.1)))
                }

                Spacer()
                controls
                    .padding(.bottom, 40)
            }
            .foregroundColor(.white)
            .padding(.horizontal)
        }
    }

    private var status: String {
        switch call.state {
        case .idle: return ""
        case .outgoing: return "يتصل…"
        case .incoming: return "مكالمة واردة"
        case .connecting: return "جاري الربط المشفّر…"
        case .active:
            let s = Int(call.duration)
            return String(format: "%02d:%02d", s / 60, s % 60)
        case .ended(let reason): return reason
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch call.state {
        case .incoming:
            HStack(spacing: 80) {
                RoundButton(icon: "phone.down.fill", color: .red, label: "رفض") { call.decline() }
                RoundButton(icon: "phone.fill", color: .green, label: "رد") { call.accept() }
            }
        case .outgoing, .connecting, .active:
            HStack(spacing: 36) {
                RoundButton(
                    icon: call.isMuted ? "mic.slash.fill" : "mic.fill",
                    color: call.isMuted ? Color.white : Color.white.opacity(0.2),
                    iconColor: call.isMuted ? .black : .white,
                    label: "كتم"
                ) { call.isMuted.toggle() }
                RoundButton(icon: "phone.down.fill", color: .red, label: "إنهاء") { call.hangUp() }
                RoundButton(
                    icon: "speaker.wave.2.fill",
                    color: call.isSpeaker ? Color.white : Color.white.opacity(0.2),
                    iconColor: call.isSpeaker ? .black : .white,
                    label: "سبيكر"
                ) { call.isSpeaker.toggle() }
            }
        default:
            EmptyView()
        }
    }
}

private struct RoundButton: View {
    let icon: String
    let color: Color
    var iconColor: Color = .white
    let label: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: action) {
                Image(systemName: icon)
                    .font(.system(size: 28))
                    .foregroundColor(iconColor)
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(color))
            }
            Text(label).font(.caption)
        }
    }
}
