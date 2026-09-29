import LocalAuthentication
import SwiftUI

/// Optional Face ID / passcode lock over the whole app.
final class AppLock: ObservableObject {
    @Published var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: "appLock") }
    }
    @Published private(set) var locked: Bool

    init() {
        let on = UserDefaults.standard.bool(forKey: "appLock")
        enabled = on
        locked = on
    }

    func lockIfNeeded() {
        if enabled { locked = true }
    }

    func unlock() {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            locked = false
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "افتح صوت") { ok, _ in
            DispatchQueue.main.async {
                if ok { withAnimation(.easeOut(duration: 0.3)) { self.locked = false } }
            }
        }
    }
}

struct LockScreen: View {
    @EnvironmentObject var lock: AppLock

    var body: some View {
        ZStack {
            Theme.gradient.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 54, weight: .bold))
                Text("صوت مقفول").font(.title2.bold())
                Button { lock.unlock() } label: {
                    Label("افتح", systemImage: "faceid")
                        .font(.headline)
                        .padding(.horizontal, 30)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(Color.white.opacity(0.2)))
                }
            }
            .foregroundColor(.white)
        }
        .onAppear { lock.unlock() }
    }
}
