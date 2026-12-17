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
