import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// iPhone Duo half-folded ("laptop") mode: desktop on the top half above the fold,
/// custom MacBook keyboard + trackpad on the bottom half.
enum LaptopMode {
    static let changed = Notification.Name("VoxlLaptopModeChanged")
    static let preferenceKey = "duoLaptopMode"

    enum Preference: Int, CaseIterable {
        case auto = 0
        case on = 1
        case off = 2

        var title: String {
            switch self {
            case .auto: return "Auto (half-folded)"
            case .on: return "Always on"
            case .off: return "Off"
            }
        }
    }

    static var preference: Preference {
        get {
            guard let raw = UserDefaults.standard.object(forKey: preferenceKey) as? Int,
                  let pref = Preference(rawValue: raw) else { return .auto }
            return pref
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: preferenceKey)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// True while the active remote session is currently showing the laptop split.
    /// Used by DuoShellViewController to hide the 250 pt sidebar and floating overlay.
    static var isSessionActive: Bool = false {
        didSet {
            guard isSessionActive != oldValue else { return }
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// A fold division region in the view's coordinate space.
    struct DivisionRect: Equatable {
        let frame: CGRect
        let isActive: Bool

        var isHorizontal: Bool { frame.width > 0 && frame.width > frame.height }
        var isVertical: Bool { frame.height > 0 && frame.height > frame.width }
    }

    enum HingeState: Equatable {
        case unknown
        case closed
        case partiallyOpen
        case fullyOpen
    }

    /// Resolved vertical split for the remote view.
    struct SplitGeometry: Equatable {
        let active: Bool
        /// Y coordinate where the top desktop half ends (above the fold).
        let topHeight: CGFloat
        /// Y coordinate where the bottom keyboard/trackpad half starts (below the fold).
        let bottomTop: CGFloat

        static let inactive = SplitGeometry(active: false, topHeight: 0, bottomTop: 0)
    }

    /// Pure-logic posture classifier: decides whether laptop mode is active and where
    /// the top/bottom halves sit, given the user preference, view size, active fold
    /// division regions (iOS 27.1+ reservedRegions), and hinge status fallback.
    static func resolve(
        preference: Preference,
        viewSize: CGSize,
        divisions: [DivisionRect],
        hinge: HingeState
    ) -> SplitGeometry {
        guard viewSize.width > 0, viewSize.height > 0 else { return .inactive }
        if preference == .off { return .inactive }

        let activeDivs = divisions.filter(\.isActive)
        let horizontal = activeDivs.first {
            $0.isHorizontal &&
            $0.frame.minY > viewSize.height * 0.15 &&
            $0.frame.maxY < viewSize.height * 0.85
        }
        let hasVertical = activeDivs.contains { $0.isVertical }

        switch preference {
        case .off:
            return .inactive
        case .on:
            if let div = horizontal {
                return SplitGeometry(active: true, topHeight: div.frame.minY, bottomTop: max(div.frame.maxY, div.frame.minY))
            }
            let mid = (viewSize.height / 2).rounded()
            return SplitGeometry(active: true, topHeight: mid, bottomTop: mid)
        case .auto:
            // Primary signal (Apple HIG / iOS 27.1): active horizontal fold division in portrait.
            if let div = horizontal, viewSize.height >= viewSize.width {
                return SplitGeometry(active: true, topHeight: div.frame.minY, bottomTop: max(div.frame.maxY, div.frame.minY))
            }
            // Fallback: hinge partially open on an unfolded Duo inner display in portrait,
            // as long as there is no active vertical (book-pose) division.
            if !hasVertical,
               hinge == .partiallyOpen,
               viewSize.height >= viewSize.width,
               min(viewSize.width, viewSize.height) >= 600 {
                let mid = (viewSize.height / 2).rounded()
                return SplitGeometry(active: true, topHeight: mid, bottomTop: mid)
            }
            return .inactive
        }
    }
}

/// Bottom-half deck layout in laptop mode: the full MacBook keyboard + trackpad deck,
/// or a large precision trackpad under a compact modifier/shortcut bar.
enum LaptopDeckLayout: Int, CaseIterable {
    case keyboard = 0
    case trackpadShortcuts = 1

    static let preferenceKey = "duoLaptopDeckLayout"
    static let changed = Notification.Name("VoxlLaptopDeckLayoutChanged")

    var title: String {
        switch self {
        case .keyboard: return "Keyboard + Trackpad"
        case .trackpadShortcuts: return "Trackpad + Shortcut Bar"
        }
    }

    /// The layout the instant toggle switches to.
    var toggled: LaptopDeckLayout { self == .keyboard ? .trackpadShortcuts : .keyboard }

    static func load(from defaults: UserDefaults = .standard) -> LaptopDeckLayout {
        guard let raw = defaults.object(forKey: preferenceKey) as? Int,
              let v = LaptopDeckLayout(rawValue: raw) else { return .keyboard }
        return v
    }

    static func save(_ v: LaptopDeckLayout, to defaults: UserDefaults = .standard) {
        defaults.set(v.rawValue, forKey: preferenceKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

/// Pure-logic contents and modifier resolution for the laptop-mode shortcut bar.
enum LaptopShortcutBar {
    struct Item: Equatable {
        enum Kind: Equatable {
            case modifier(Int)
            /// A key tap, optionally with its own modifiers (e.g. Cmd+C).
            case key(keysym: Int, modifiers: [Int], repeats: Bool)
            /// Switches back to the full keyboard deck.
            case showKeyboard
        }
        let label: String
        let windowsLabel: String?
        let kind: Kind
        let accessibility: String
    }

    static let cmd = LaptopKeyboardLayout.cmdSym

    static let items: [Item] = [
        Item(label: "⌘", windowsLabel: "Win", kind: .modifier(cmd), accessibility: "Command"),
        Item(label: "⌥", windowsLabel: "Alt", kind: .modifier(LaptopKeyboardLayout.altSym), accessibility: "Option"),
        Item(label: "⌃", windowsLabel: "Ctrl", kind: .modifier(LaptopKeyboardLayout.ctrlSym), accessibility: "Control"),
        Item(label: "⇧", windowsLabel: "Shift", kind: .modifier(LaptopKeyboardLayout.shiftSym), accessibility: "Shift"),
        Item(label: "esc", windowsLabel: nil, kind: .key(keysym: 0xff1b, modifiers: [], repeats: false), accessibility: "Escape"),
        Item(label: "⇥", windowsLabel: nil, kind: .key(keysym: 0xff09, modifiers: [], repeats: false), accessibility: "Tab"),
        Item(label: "⌘Space", windowsLabel: "Win+Space", kind: .key(keysym: 0x20, modifiers: [cmd], repeats: false), accessibility: "Command Space"),
        Item(label: "⌘Tab", windowsLabel: "Win+Tab", kind: .key(keysym: 0xff09, modifiers: [cmd], repeats: false), accessibility: "Command Tab"),
        Item(label: "⌘C", windowsLabel: "Ctrl+C", kind: .key(keysym: 0x63, modifiers: [cmd], repeats: false), accessibility: "Copy"),
        Item(label: "⌘V", windowsLabel: "Ctrl+V", kind: .key(keysym: 0x76, modifiers: [cmd], repeats: false), accessibility: "Paste"),
        Item(label: "⌘Z", windowsLabel: "Ctrl+Z", kind: .key(keysym: 0x7a, modifiers: [cmd], repeats: false), accessibility: "Undo"),
        Item(label: "⌘W", windowsLabel: "Ctrl+W", kind: .key(keysym: 0x77, modifiers: [cmd], repeats: false), accessibility: "Close window"),
        Item(label: "◀", windowsLabel: nil, kind: .key(keysym: 0xff51, modifiers: [], repeats: true), accessibility: "Left arrow"),
        Item(label: "▲", windowsLabel: nil, kind: .key(keysym: 0xff52, modifiers: [], repeats: true), accessibility: "Up arrow"),
        Item(label: "▼", windowsLabel: nil, kind: .key(keysym: 0xff54, modifiers: [], repeats: true), accessibility: "Down arrow"),
        Item(label: "▶", windowsLabel: nil, kind: .key(keysym: 0xff53, modifiers: [], repeats: true), accessibility: "Right arrow"),
        Item(label: "⌨ Keyboard", windowsLabel: nil, kind: .showKeyboard, accessibility: "Show full keyboard"),
    ]

    static func label(for item: Item, windowsStyle: Bool) -> String {
        windowsStyle ? (item.windowsLabel ?? item.label) : item.label
    }

    /// Modifiers sent with a bar key: the item's own modifiers plus any sticky/held
    /// bar modifiers, in the keyboard's deterministic order, without duplicates.
    static func resolve(itemModifiers: [Int], activeModifiers: Set<Int>) -> [Int] {
        let all = activeModifiers.union(itemModifiers)
        return LaptopKeyboardLayout.modifierOrder.filter { all.contains($0) }
    }
}

/// How finger touches on the remote stream canvas are interpreted.
enum RemoteInputMode: String, CaseIterable {
    /// Tap/drag act directly at the touched point on the Mac screen.
    case directTouch
    /// Relative pointer movement, tap to click, two-finger right-click and scroll.
    case trackpad

    static let preferenceKey = "remoteInputMode"

    var title: String { self == .trackpad ? "Trackpad" : "Direct Touch" }
    var symbolName: String { self == .trackpad ? "rectangle.and.hand.point.up.left" : "hand.point.up.left" }
    var toggled: RemoteInputMode { self == .trackpad ? .directTouch : .trackpad }
    var isTrackpad: Bool { self == .trackpad }

    /// Trackpad is the historical default.
    static func load(from defaults: UserDefaults = .standard) -> RemoteInputMode {
        guard let raw = defaults.string(forKey: preferenceKey), let m = RemoteInputMode(rawValue: raw) else { return .trackpad }
        return m
    }

    static func save(_ m: RemoteInputMode, to defaults: UserDefaults = .standard) {
        defaults.set(m.rawValue, forKey: preferenceKey)
    }
}

#if canImport(UIKit)
/// Watches iPhone Duo hinge updates and queries fold division regions on iOS 27.1+.
/// Safely degrades to no-op on iOS 18..27.0.
final class FoldObserver {
    private(set) var hingeState: LaptopMode.HingeState = .unknown

    func attach(to view: UIView, onChange: @escaping () -> Void) {
        if #available(iOS 27.1, *) {
            let interaction = UIHingeInteraction { [weak self] _, update in
                guard let self else { return }
                let next: LaptopMode.HingeState
                switch update.hinge?.status {
                case .closed: next = .closed
                case .partiallyOpen: next = .partiallyOpen
                case .fullyOpen: next = .fullyOpen
                case .unknown, .none: next = .unknown
                @unknown default: next = .unknown
                }
                if next != self.hingeState {
                    self.hingeState = next
                    onChange()
                }
            }
            view.addInteraction(interaction)
        }
    }

    func divisions(in view: UIView) -> [LaptopMode.DivisionRect] {
        if #available(iOS 27.1, *) {
            return view.reservedRegions(kind: .division).map {
                LaptopMode.DivisionRect(frame: $0.frame, isActive: $0.isActive)
            }
        }
        return []
    }
}
#endif
