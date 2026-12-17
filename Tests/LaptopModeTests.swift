/// Logic checks for LaptopMode posture resolution and LaptopKeyboardLayout key/modifier mapping.
/// Run via Tests/verify-laptop-mode.sh (standalone swiftc, no signed test host needed).

import CoreGraphics
import Foundation

@main
enum LaptopModeTests {
    static func main() {
        var failed = 0
        func expect(_ cond: Bool, _ msg: String) {
            if !cond {
                fputs("FAIL: \(msg)\n", stderr)
                failed += 1
            }
        }

        let duoPortrait = CGSize(width: 669, height: 951)
        let duoLandscape = CGSize(width: 951, height: 669)
        let duoCover = CGSize(width: 466, height: 678)
        let regularPhone = CGSize(width: 393, height: 852)

        let horizActive = LaptopMode.DivisionRect(frame: CGRect(x: 0, y: 470, width: 669, height: 11), isActive: true)
        let horizInactive = LaptopMode.DivisionRect(frame: CGRect(x: 0, y: 470, width: 669, height: 11), isActive: false)
        let horizThin = LaptopMode.DivisionRect(frame: CGRect(x: 0, y: 475, width: 669, height: 0), isActive: true)
        let vertActive = LaptopMode.DivisionRect(frame: CGRect(x: 470, y: 0, width: 11, height: 669), isActive: true)

        // 1. Auto + active horizontal division in portrait -> active at exact fold bounds.
        let r1 = LaptopMode.resolve(preference: .auto, viewSize: duoPortrait, divisions: [horizActive], hinge: .partiallyOpen)
        expect(r1 == .init(active: true, topHeight: 470, bottomTop: 481), "auto horizontal fold: \(r1)")

        // Zero-height horizontal fold line still triggers.
        let r1b = LaptopMode.resolve(preference: .auto, viewSize: duoPortrait, divisions: [horizThin], hinge: .partiallyOpen)
        expect(r1b == .init(active: true, topHeight: 475, bottomTop: 475), "auto zero-height horizontal fold: \(r1b)")

        // 2. Auto + flat/inactive division -> inactive.
        let r2 = LaptopMode.resolve(preference: .auto, viewSize: duoPortrait, divisions: [horizInactive], hinge: .fullyOpen)
        expect(!r2.active, "auto flat Duo stays inactive")

        // 3. Auto + book pose (landscape + vertical fold) -> inactive.
        let r3 = LaptopMode.resolve(preference: .auto, viewSize: duoLandscape, divisions: [vertActive], hinge: .partiallyOpen)
        expect(!r3.active, "auto book pose stays inactive")

        // 4. Auto + hinge fallback (partiallyOpen on unfolded Duo portrait, empty divisions) -> active at midpoint.
        let r4 = LaptopMode.resolve(preference: .auto, viewSize: duoPortrait, divisions: [], hinge: .partiallyOpen)
        expect(r4 == .init(active: true, topHeight: 476, bottomTop: 476), "auto hinge fallback: \(r4)")

        // 5. Auto + regular phone or folded cover screen -> inactive even if hinge unknown/closed.
        let r5 = LaptopMode.resolve(preference: .auto, viewSize: regularPhone, divisions: [], hinge: .unknown)
        expect(!r5.active, "auto regular phone inactive")
        let r5b = LaptopMode.resolve(preference: .auto, viewSize: duoCover, divisions: [], hinge: .partiallyOpen)
        expect(!r5b.active, "auto narrow cover screen does not trigger fallback")

        // 6. Manual Off overrides active horizontal fold.
        let r6 = LaptopMode.resolve(preference: .off, viewSize: duoPortrait, divisions: [horizActive], hinge: .partiallyOpen)
        expect(!r6.active, "off overrides fold")

        // 7. Manual On forces midpoint split when flat, and snaps to active fold when folded.
        let r7 = LaptopMode.resolve(preference: .on, viewSize: duoPortrait, divisions: [], hinge: .fullyOpen)
        expect(r7 == .init(active: true, topHeight: 476, bottomTop: 476), "on flat splits midpoint: \(r7)")
        let r7b = LaptopMode.resolve(preference: .on, viewSize: duoPortrait, divisions: [horizActive], hinge: .partiallyOpen)
        expect(r7b == .init(active: true, topHeight: 470, bottomTop: 481), "on folded snaps to fold: \(r7b)")

        // 8. Zero view size -> inactive.
        let r8 = LaptopMode.resolve(preference: .on, viewSize: .zero, divisions: [], hinge: .partiallyOpen)
        expect(!r8.active, "zero size inactive")

        // 9. Keyboard layout checks: Mac vs Windows bottom row labels and keysyms.
        let macBottom = LaptopKeyboardLayout.bottomRowLeading(windowsStyle: false)
        expect(macBottom.map(\.label) == ["ctrl", "⌥", "⌘", "space", "⌘"], "mac bottom labels: \(macBottom.map(\.label))")
        let winBottom = LaptopKeyboardLayout.bottomRowLeading(windowsStyle: true)
        expect(winBottom.map(\.label) == ["Ctrl", "Win", "Alt", "space", "Alt"], "win bottom labels: \(winBottom.map(\.label))")

        // 10. Key/modifier resolution.
        let keyA = LaptopKey.letter("a")
        let key1 = LaptopKey.char("1", shifted: "!")
        let keyZ = LaptopKey.letter("z")
        let keyBS = LaptopKey("⌫", sym: 0xff08, isSpecial: true, repeats: true)

        let t1 = LaptopKeyboardLayout.resolveTap(key: keyA, activeModifiers: [])
        expect(t1.modifiers.isEmpty && t1.keysym == 0x61, "plain a -> 0x61")

        let t2 = LaptopKeyboardLayout.resolveTap(key: keyA, activeModifiers: [LaptopKeyboardLayout.shiftSym])
        expect(t2.modifiers == [LaptopKeyboardLayout.shiftSym] && t2.keysym == 0x41, "Shift+a -> Shift + 'A'")

        let t3 = LaptopKeyboardLayout.resolveTap(key: key1, activeModifiers: [LaptopKeyboardLayout.shiftSym])
        expect(t3.modifiers == [LaptopKeyboardLayout.shiftSym] && t3.keysym == 0x21, "Shift+1 -> Shift + '!'")

        let t4 = LaptopKeyboardLayout.resolveTap(key: keyZ, activeModifiers: [LaptopKeyboardLayout.cmdSym, LaptopKeyboardLayout.shiftSym])
        expect(t4.modifiers == [LaptopKeyboardLayout.cmdSym, LaptopKeyboardLayout.shiftSym] && t4.keysym == 0x7a, "Cmd+Shift+z keeps unshifted 'z' for shortcut")

        let t5 = LaptopKeyboardLayout.resolveTap(key: keyBS, activeModifiers: [LaptopKeyboardLayout.altSym])
        expect(t5.modifiers == [LaptopKeyboardLayout.altSym] && t5.keysym == 0xff08, "Alt+Backspace")

        // Verify all 4 top rows are non-empty and arrows have expected X11 keysyms.
        expect(LaptopKeyboardLayout.topRows.count == 4, "4 top rows")
        expect(LaptopKeyboardLayout.topRows[0].first?.keysym == 0xff1b, "row 0 starts with Esc")
        expect(LaptopKeyboardLayout.topRows[0].last?.keysym == 0xff08, "row 0 ends with Backspace")
        expect(LaptopKeyboardLayout.arrowLeft.keysym == 0xff51 && LaptopKeyboardLayout.arrowUp.keysym == 0xff52 &&
               LaptopKeyboardLayout.arrowDown.keysym == 0xff54 && LaptopKeyboardLayout.arrowRight.keysym == 0xff53, "arrow keysyms")

        if failed > 0 {
            fputs("\(failed) failure(s)\n", stderr)
            exit(1)
        }
        print("LaptopModeTests: all checks passed")
    }
}
