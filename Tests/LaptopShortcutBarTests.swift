/// Logic checks for the laptop-mode deck layout toggle, the shortcut bar contents/keysyms,
/// and Direct Touch vs Trackpad input mode persistence.
/// Run via Tests/verify-laptop-shortcut-bar.sh.

import Foundation

@main
enum LaptopShortcutBarTests {
    static func main() {
        var failed = 0
        func expect(_ cond: Bool, _ msg: String) {
            if !cond { fputs("FAIL: \(msg)\n", stderr); failed += 1 }
        }
        let suite = "voxl.shortcutbar.tests." + UUID().uuidString
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }

        // 1. Deck layout defaults to the keyboard deck and persists both ways.
        expect(LaptopDeckLayout.load(from: d) == .keyboard, "default deck layout is keyboard")
        LaptopDeckLayout.save(.trackpadShortcuts, to: d)
        expect(LaptopDeckLayout.load(from: d) == .trackpadShortcuts, "trackpad+shortcuts persisted")
        expect(LaptopDeckLayout.load(from: UserDefaults(suiteName: suite)!) == .trackpadShortcuts, "persisted across defaults instances")
        LaptopDeckLayout.save(.keyboard, to: d)
        expect(LaptopDeckLayout.load(from: d) == .keyboard, "keyboard persisted")
        d.set(99, forKey: LaptopDeckLayout.preferenceKey)
        expect(LaptopDeckLayout.load(from: d) == .keyboard, "unknown raw value falls back to keyboard")
        expect(LaptopDeckLayout.keyboard.toggled == .trackpadShortcuts && LaptopDeckLayout.trackpadShortcuts.toggled == .keyboard, "toggle flips layouts")
        expect(LaptopDeckLayout.preferenceKey != LaptopMode.preferenceKey, "deck layout key separate from Auto/Always/Off")

        // 2. Shortcut bar contents and keysyms.
        let items = LaptopShortcutBar.items
        func find(_ label: String) -> LaptopShortcutBar.Item? { items.first { $0.label == label } }
        let mods: [(String, Int)] = [("⌘", 0xffeb), ("⌥", 0xffe9), ("⌃", 0xffe3), ("⇧", 0xffe1)]
        for (l, sym) in mods {
            expect(find(l)?.kind == .modifier(sym), "modifier \(l) = \(String(sym, radix: 16))")
        }
        expect(Array(items.prefix(4).map(\.label)) == ["⌘", "⌥", "⌃", "⇧"], "modifiers lead the bar")
        typealias K = LaptopShortcutBar.Item.Kind
        let keys: [(String, K)] = [
            ("esc", .key(keysym: 0xff1b, modifiers: [], repeats: false)),
            ("⇥", .key(keysym: 0xff09, modifiers: [], repeats: false)),
            ("⌘Space", .key(keysym: 0x20, modifiers: [0xffeb], repeats: false)),
            ("⌘Tab", .key(keysym: 0xff09, modifiers: [0xffeb], repeats: false)),
            ("⌘C", .key(keysym: 0x63, modifiers: [0xffeb], repeats: false)),
            ("⌘V", .key(keysym: 0x76, modifiers: [0xffeb], repeats: false)),
            ("⌘Z", .key(keysym: 0x7a, modifiers: [0xffeb], repeats: false)),
            ("⌘W", .key(keysym: 0x77, modifiers: [0xffeb], repeats: false)),
            ("◀", .key(keysym: 0xff51, modifiers: [], repeats: true)),
            ("▲", .key(keysym: 0xff52, modifiers: [], repeats: true)),
            ("▼", .key(keysym: 0xff54, modifiers: [], repeats: true)),
            ("▶", .key(keysym: 0xff53, modifiers: [], repeats: true)),
        ]
        for (l, k) in keys { expect(find(l)?.kind == k, "bar key \(l)") }
        expect(items.last?.kind == .showKeyboard, "last bar item switches to the full keyboard")
        expect(Set(items.map(\.label)).count == items.count, "bar labels unique")

        // 3. Modifier resolution: sticky modifiers combine with chord modifiers, ordered, no dupes.
        let cmd = LaptopKeyboardLayout.cmdSym, shift = LaptopKeyboardLayout.shiftSym
        expect(LaptopShortcutBar.resolve(itemModifiers: [cmd], activeModifiers: []) == [cmd], "Cmd+C alone")
        expect(LaptopShortcutBar.resolve(itemModifiers: [cmd], activeModifiers: [shift]) == [cmd, shift], "sticky Shift + Cmd+Z -> Cmd+Shift")
        expect(LaptopShortcutBar.resolve(itemModifiers: [cmd], activeModifiers: [cmd]) == [cmd], "held Cmd + Cmd+C not duplicated")
        expect(LaptopShortcutBar.resolve(itemModifiers: [], activeModifiers: [shift]) == [shift], "sticky Shift + Tab")
        expect(LaptopShortcutBar.resolve(itemModifiers: [], activeModifiers: [shift, LaptopKeyboardLayout.ctrlSym]) == [LaptopKeyboardLayout.ctrlSym, shift], "ctrl before shift")

        // 4. Input mode persistence; default stays Trackpad.
        expect(RemoteInputMode.load(from: d) == .trackpad, "default input mode is trackpad")
        RemoteInputMode.save(.directTouch, to: d)
        expect(RemoteInputMode.load(from: UserDefaults(suiteName: suite)!) == .directTouch, "direct touch persisted")
        RemoteInputMode.save(.trackpad, to: d)
        expect(RemoteInputMode.load(from: d) == .trackpad, "trackpad persisted")
        d.set("bogus", forKey: RemoteInputMode.preferenceKey)
        expect(RemoteInputMode.load(from: d) == .trackpad, "unknown value falls back to trackpad")
        expect(RemoteInputMode.trackpad.toggled == .directTouch && RemoteInputMode.directTouch.toggled == .trackpad, "input toggle flips")
        expect(RemoteInputMode.directTouch.title == "Direct Touch" && RemoteInputMode.trackpad.title == "Trackpad", "mode labels")
        expect(RemoteInputMode.preferenceKey != "hpTrackpad", "voxl input mode key separate from HP")

        if failed > 0 { fputs("\(failed) failure(s)\n", stderr); exit(1) }
        print("LaptopShortcutBarTests: all checks passed")
    }
}
