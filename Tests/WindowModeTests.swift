import Foundation

@main
struct WindowModeTests {
    static func assertEq<T: Equatable>(_ a: T, _ b: T, _ msg: String = "", file: StaticString = #file, line: UInt = #line) {
        if a != b {
            fputs("FAIL \(file):\(line): \(a) != \(b) \(msg)\n", stderr)
            exit(1)
        }
    }

    static func main() {
        // 1. Command formatting
        assertEq(WindowModeProtocol.commandList(), "wl")
        assertEq(WindowModeProtocol.commandPin(42), "wm,42")
        assertEq(WindowModeProtocol.commandFollow(), "wm,follow")
        assertEq(WindowModeProtocol.commandExit(), "wm,0")
        assertEq(WindowModeProtocol.commandResize(on: false, width: 800, height: 600), "wr,0")
        assertEq(WindowModeProtocol.commandResize(on: true, width: 1170, height: 844), "wr,1,1170,844")
        assertEq(WindowModeProtocol.commandResize(on: true, width: 20, height: 99999), "wr,1,100,4320")

        // 2. Viewport sizing (including Duo Laptop Mode top half)
        let vp = WindowModeProtocol.targetViewportSize(widthPoints: 390, heightPoints: 422, scale: 3.0)
        assertEq(vp.0, 1170)
        assertEq(vp.1, 1266)

        // 3. Parsing windows list
        let rawList: [String: Any] = [
            "t": "windows",
            "ax": true,
            "list": [
                ["id": 101, "title": "Inbox", "app": "Mail", "pid": 55, "x": 10.0, "y": 25.0, "w": 800.0, "h": 600.0],
                ["id": 0, "title": "Ignored", "app": "Bad", "pid": 1],
            ],
        ]
        let parsed = WindowModeProtocol.parseWindowsList(rawList)
        assertEq(parsed.ax, true)
        assertEq(parsed.list.count, 1)
        assertEq(parsed.list[0].id, 101)
        assertEq(parsed.list[0].app, "Mail")

        // 4. Parsing win state enter + exit
        var st = WindowModeState(available: true, axTrusted: true, autoResize: true)
        st = WindowModeProtocol.parseWinState([
            "t": "win", "id": 101, "follow": true, "w": 1600, "h": 1200,
            "title": "Inbox", "app": "Mail", "ax": true, "resized": true,
        ], current: st)
        assertEq(st.active, true)
        assertEq(st.windowId, 101)
        assertEq(st.follow, true)
        assertEq(st.width, 1600)
        assertEq(st.height, 1200)
        assertEq(st.resized, true)
        assertEq(st.autoResize, true)

        st = WindowModeProtocol.parseWinState([
            "t": "win", "id": 0, "w": 1920, "h": 1080, "ax": true,
        ], current: st)
        assertEq(st.active, false)
        assertEq(st.windowId, 0)
        assertEq(st.resized, false)
        assertEq(st.available, true)

        print("WindowModeTests: all assertions passed")
    }
}
