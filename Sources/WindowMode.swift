import Foundation

/// A shareable macOS window returned by `{"t":"windows"}`.
struct RemoteWindow: Equatable {
    let id: Int
    let title: String
    let app: String
    let pid: Int
    let x: Double
    let y: Double
    let w: Double
    let h: Double
}

/// Client-side state for single-app window mode (`--window-mode`).
struct WindowModeState: Equatable {
    var available: Bool = false
    var axTrusted: Bool = false
    var active: Bool = false
    var windowId: Int = 0
    var follow: Bool = false
    var width: Int = 0
    var height: Int = 0
    var title: String = ""
    var app: String = ""
    var resized: Bool = false
    var autoResize: Bool = false

    mutating func resetForDesktop() {
        active = false
        windowId = 0
        follow = false
        width = 0
        height = 0
        title = ""
        app = ""
        resized = false
    }

    mutating func resetForDisconnect() {
        resetForDesktop()
        available = false
        axTrusted = false
    }
}

/// Pure protocol parsing, command formatting, and viewport sizing for window mode.
enum WindowModeProtocol {
    static func commandList() -> String { "wl" }
    static func commandPin(_ id: Int) -> String { "wm,\(id)" }
    static func commandFollow() -> String { "wm,follow" }
    static func commandExit() -> String { "wm,0" }

    static func commandResize(on: Bool, width: Int, height: Int) -> String {
        guard on else { return "wr,0" }
        let w = min(max(width, 100), 7680)
        let h = min(max(height, 100), 4320)
        return "wr,1,\(w),\(h)"
    }

    /// Computes a clamped target viewport size (in pixels) for `wr,1,<w>,<h>`.
    static func targetViewportSize(widthPoints: Double, heightPoints: Double, scale: Double) -> (Int, Int) {
        let s = max(1.0, min(scale, 4.0))
        let w = Int((max(widthPoints, 100.0) * s).rounded())
        let h = Int((max(heightPoints, 100.0) * s).rounded())
        return (min(max(w, 100), 7680), min(max(h, 100), 4320))
    }

    static func parseWindowsList(_ j: [String: Any]) -> (ax: Bool, list: [RemoteWindow]) {
        let ax = j["ax"] as? Bool ?? false
        let raw = j["list"] as? [[String: Any]] ?? []
        let list: [RemoteWindow] = raw.compactMap { item in
            guard let id = item["id"] as? Int, id > 0 else { return nil }
            let title = item["title"] as? String ?? ""
            let app = item["app"] as? String ?? ""
            let pid = item["pid"] as? Int ?? 0
            let x = (item["x"] as? NSNumber)?.doubleValue ?? 0
            let y = (item["y"] as? NSNumber)?.doubleValue ?? 0
            let w = (item["w"] as? NSNumber)?.doubleValue ?? 0
            let h = (item["h"] as? NSNumber)?.doubleValue ?? 0
            return RemoteWindow(id: id, title: title, app: app, pid: pid, x: x, y: y, w: w, h: h)
        }
        return (ax, list)
    }

    static func parseWinState(_ j: [String: Any], current: WindowModeState) -> WindowModeState {
        var next = current
        let id = j["id"] as? Int ?? 0
        next.axTrusted = j["ax"] as? Bool ?? current.axTrusted
        if id <= 0 {
            next.resetForDesktop()
            return next
        }
        next.active = true
        next.windowId = id
        next.follow = j["follow"] as? Bool ?? false
        next.width = j["w"] as? Int ?? current.width
        next.height = j["h"] as? Int ?? current.height
        next.title = j["title"] as? String ?? ""
        next.app = j["app"] as? String ?? ""
        next.resized = j["resized"] as? Bool ?? false
        return next
    }
}
