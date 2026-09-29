import SwiftUI
import UIKit

/// User-selectable UI direction (Profile ▸ اتجاه الواجهة).
enum UIDirection: String, CaseIterable, Identifiable {
    case auto, rtl, ltr

    static let storageKey = "uiDirection"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "تلقائي (حسب لغة الجوال)"
        case .rtl: return "من اليمين لليسار"
        case .ltr: return "من اليسار لليمين"
        }
    }

    static var current: UIDirection {
        UIDirection(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .auto
    }

    /// UIKit parts (navigation bar, tab bar, sheets) follow this; SwiftUI follows `DirectionModifier`.
    static func applyToUIKit() {
        let attribute: UISemanticContentAttribute
        switch current {
        case .auto: attribute = .unspecified
        case .rtl: attribute = .forceRightToLeft
        case .ltr: attribute = .forceLeftToRight
        }
        UIView.appearance().semanticContentAttribute = attribute
        UINavigationBar.appearance().semanticContentAttribute = attribute
        UITabBar.appearance().semanticContentAttribute = attribute
        UISearchBar.appearance().semanticContentAttribute = attribute
    }
}

struct DirectionModifier: ViewModifier {
    @AppStorage(UIDirection.storageKey) private var raw = UIDirection.auto.rawValue

    func body(content: Content) -> some View {
        switch UIDirection(rawValue: raw) ?? .auto {
        case .auto: content
        case .rtl: content.environment(\.layoutDirection, .rightToLeft)
        case .ltr: content.environment(\.layoutDirection, .leftToRight)
        }
    }
}

extension View {
    func appDirection() -> some View { modifier(DirectionModifier()) }

    /// For fields where people type English (IDs, keys): always left-to-right.
    func englishInput() -> some View {
        environment(\.layoutDirection, .leftToRight)
            .multilineTextAlignment(.leading)
    }
}

extension String {
    /// Wraps text in a Unicode left-to-right isolate so "@ahmad" never shows up as "ahmad@" inside Arabic UI.
    var ltr: String { "\u{2066}\(self)\u{2069}" }

    /// True when the first letter is Arabic/Hebrew/Persian etc.
    var isRTLText: Bool {
        for scalar in unicodeScalars {
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: return true
            default:
                if CharacterSet.letters.contains(scalar) { return false }
            }
        }
        return false
    }
}

extension String {
    /// Arabic stays as is; anything else is isolated left-to-right.
    var bidiSafe: String { isRTLText ? self : ltr }
}
