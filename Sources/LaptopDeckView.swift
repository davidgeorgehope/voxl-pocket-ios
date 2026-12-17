import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Key definition for the custom MacBook-style laptop-mode keyboard.
struct LaptopKey: Equatable {
    let label: String
    let shiftedLabel: String?
    let keysym: Int
    let shiftedKeysym: Int?
    let weight: CGFloat
    let isModifier: Bool
    let isSpecial: Bool
    let repeats: Bool

    init(
        _ label: String,
        shifted: String? = nil,
        sym: Int,
        shiftedSym: Int? = nil,
        weight: CGFloat = 1.0,
        isModifier: Bool = false,
        isSpecial: Bool = false,
        repeats: Bool = false
    ) {
        self.label = label
        self.shiftedLabel = shifted
        self.keysym = sym
        self.shiftedKeysym = shiftedSym
        self.weight = weight
        self.isModifier = isModifier
        self.isSpecial = isSpecial
        self.repeats = repeats
    }

    static func char(_ ch: String, shifted: String, weight: CGFloat = 1.0) -> LaptopKey {
        let sym = Int(ch.unicodeScalars.first!.value)
        let sSym = Int(shifted.unicodeScalars.first!.value)
        return LaptopKey(ch, shifted: shifted, sym: sym, shiftedSym: sSym, weight: weight)
    }

    static func letter(_ lower: String) -> LaptopKey {
        char(lower, shifted: lower.uppercased())
    }
}

/// Pure-logic layout and modifier resolution for the MacBook-style touch keyboard.
enum LaptopKeyboardLayout {
    static let shiftSym = 0xffe1
    static let ctrlSym = 0xffe3
    static let altSym = 0xffe9
    static let cmdSym = 0xffeb

    /// Deterministic modifier send order.
    static let modifierOrder = [ctrlSym, altSym, cmdSym, shiftSym]

    /// The first four full rows (number row, QWERTY, home row, bottom alpha row).
    static let topRows: [[LaptopKey]] = [
        [
            LaptopKey("esc", sym: 0xff1b, weight: 1.25, isSpecial: true),
            .char("1", shifted: "!"), .char("2", shifted: "@"), .char("3", shifted: "#"),
            .char("4", shifted: "$"), .char("5", shifted: "%"), .char("6", shifted: "^"),
            .char("7", shifted: "&"), .char("8", shifted: "*"), .char("9", shifted: "("),
            .char("0", shifted: ")"), .char("-", shifted: "_"), .char("=", shifted: "+"),
            LaptopKey("⌫", sym: 0xff08, weight: 1.55, isSpecial: true, repeats: true),
        ],
        [
            LaptopKey("⇥", sym: 0xff09, weight: 1.45, isSpecial: true),
            .letter("q"), .letter("w"), .letter("e"), .letter("r"), .letter("t"),
            .letter("y"), .letter("u"), .letter("i"), .letter("o"), .letter("p"),
            .char("[", shifted: "{"), .char("]", shifted: "}"), .char("\\", shifted: "|", weight: 1.35),
        ],
        [
            .char("`", shifted: "~", weight: 1.55),
            .letter("a"), .letter("s"), .letter("d"), .letter("f"), .letter("g"),
            .letter("h"), .letter("j"), .letter("k"), .letter("l"),
            .char(";", shifted: ":"), .char("'", shifted: "\""),
            LaptopKey("⏎", sym: 0xff0d, weight: 1.95, isSpecial: true),
        ],
        [
            LaptopKey("⇧", sym: shiftSym, weight: 2.0, isModifier: true, isSpecial: true),
            .letter("z"), .letter("x"), .letter("c"), .letter("v"), .letter("b"),
            .letter("n"), .letter("m"),
            .char(",", shifted: "<"), .char(".", shifted: ">"), .char("/", shifted: "?"),
            LaptopKey("⇧", sym: shiftSym, weight: 2.0, isModifier: true, isSpecial: true),
        ],
    ]

    /// Bottom row keys to the left of the inverted-T arrow cluster, labelled for host OS.
    static func bottomRowLeading(windowsStyle: Bool) -> [LaptopKey] {
        if windowsStyle {
            return [
                LaptopKey("Ctrl", sym: ctrlSym, weight: 1.25, isModifier: true, isSpecial: true),
                LaptopKey("Win", sym: cmdSym, weight: 1.15, isModifier: true, isSpecial: true),
                LaptopKey("Alt", sym: altSym, weight: 1.15, isModifier: true, isSpecial: true),
                LaptopKey("space", sym: 0x20, weight: 4.85, isSpecial: false),
                LaptopKey("Alt", sym: altSym, weight: 1.15, isModifier: true, isSpecial: true),
            ]
        }
        return [
            LaptopKey("ctrl", sym: ctrlSym, weight: 1.15, isModifier: true, isSpecial: true),
            LaptopKey("⌥", sym: altSym, weight: 1.15, isModifier: true, isSpecial: true),
            LaptopKey("⌘", sym: cmdSym, weight: 1.35, isModifier: true, isSpecial: true),
            LaptopKey("space", sym: 0x20, weight: 4.75, isSpecial: false),
            LaptopKey("⌘", sym: cmdSym, weight: 1.25, isModifier: true, isSpecial: true),
        ]
    }

    static let arrowLeft = LaptopKey("◀", sym: 0xff51, weight: 1.0, isSpecial: true, repeats: true)
    static let arrowUp = LaptopKey("▲", sym: 0xff52, weight: 1.0, isSpecial: true, repeats: true)
    static let arrowDown = LaptopKey("▼", sym: 0xff54, weight: 1.0, isSpecial: true, repeats: true)
    static let arrowRight = LaptopKey("▶", sym: 0xff53, weight: 1.0, isSpecial: true, repeats: true)

    /// Resolves which modifier keysyms and primary keysym to send for a key tap.
    /// When Shift is the only modifier, sends the shifted glyph keysym (e.g. 'A', '!');
    /// when combined with Ctrl/Alt/Cmd, sends the unshifted base keysym for shortcuts.
    static func resolveTap(key: LaptopKey, activeModifiers: Set<Int>) -> (modifiers: [Int], keysym: Int) {
        let ordered = modifierOrder.filter { activeModifiers.contains($0) }
        let shiftOn = activeModifiers.contains(shiftSym)
        let shortcutMod = activeModifiers.contains(ctrlSym)
            || activeModifiers.contains(altSym)
            || activeModifiers.contains(cmdSym)
        let sym = (shiftOn && !shortcutMod) ? (key.shiftedKeysym ?? key.keysym) : key.keysym
        return (ordered, sym)
    }
}

#if canImport(UIKit)
protocol LaptopDeckDelegate: AnyObject {
    func laptopDeckKeyTap(modifiers: [Int], keysym: Int)
    func laptopDeckTrackpadMove(_ delta: CGPoint)
    func laptopDeckTrackpadClick(button: Int)
    func laptopDeckTrackpadButton(_ button: Int, down: Bool)
    func laptopDeckTrackpadScroll(_ delta: CGPoint)
    func laptopDeckTrackpadScrollEnd()
}

/// Bottom-half laptop deck: MacBook-style touch keyboard above a multi-touch trackpad.
final class LaptopDeckView: UIView, UIGestureRecognizerDelegate {
    weak var delegate: LaptopDeckDelegate?

    private let divider = UIView()
    private let keyboardContainer = UIView()
    private let trackpadView = UIView()
    private let trackpadHint = UILabel()

    private var windowsStyle = false
    private var stickyModifiers: Set<Int> = []
    private var heldModifiers: Set<Int> = []
    private var chordUsed: Set<Int> = []
    private var keyButtons: [(UIButton, LaptopKey)] = []

    private var repeatTimer: Timer?
    private var repeatingKey: LaptopKey?
    private var lastLongPoint = CGPoint.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.09, alpha: 1)
        isMultipleTouchEnabled = true

        divider.backgroundColor = UIColor(white: 0.22, alpha: 1)
        addSubview(divider)

        keyboardContainer.isMultipleTouchEnabled = true
        addSubview(keyboardContainer)

        trackpadView.backgroundColor = UIColor(white: 0.145, alpha: 1)
        trackpadView.layer.cornerRadius = 12
        trackpadView.layer.borderWidth = 1
        trackpadView.layer.borderColor = UIColor(white: 0.24, alpha: 1).cgColor
        trackpadView.isMultipleTouchEnabled = true
        addSubview(trackpadView)

        trackpadHint.text = "TRACKPAD"
        trackpadHint.font = .systemFont(ofSize: 10, weight: .semibold)
        trackpadHint.textColor = UIColor(white: 1, alpha: 0.16)
        trackpadHint.textAlignment = .center
        trackpadHint.isUserInteractionEnabled = false
        trackpadView.addSubview(trackpadHint)

        rebuildKeys()
        setupTrackpadGestures()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { stopRepeat() }

    func updateHostOS(windowsStyle: Bool) {
        guard windowsStyle != self.windowsStyle else { return }
        self.windowsStyle = windowsStyle
        rebuildKeys()
        setNeedsLayout()
    }

    func resetState() {
        stopRepeat()
        stickyModifiers.removeAll()
        heldModifiers.removeAll()
        chordUsed.removeAll()
        refreshKeyAppearance()
    }

    private var activeModifiers: Set<Int> { stickyModifiers.union(heldModifiers) }

    // MARK: key construction & layout

    private func makeKeyButton(_ key: LaptopKey) -> UIButton {
        let b = UIButton(type: .custom)
        b.layer.cornerRadius = 6
        b.layer.cornerCurve = .continuous
        b.titleLabel?.font = .systemFont(ofSize: key.isSpecial ? 13 : 16, weight: key.isSpecial ? .medium : .regular)
        b.titleLabel?.adjustsFontSizeToFitWidth = true
        b.titleLabel?.minimumScaleFactor = 0.7
        b.setTitleColor(.white, for: .normal)
        b.setTitle(key.label, for: .normal)
        b.isMultipleTouchEnabled = true
        b.addTarget(self, action: #selector(keyTouchDown(_:)), for: .touchDown)
        b.addTarget(self, action: #selector(keyTouchUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        keyButtons.append((b, key))
        keyboardContainer.addSubview(b)
        return b
    }

    private var rowButtonGroups: [[(UIButton, CGFloat)]] = []
    private var bottomLeadingButtons: [(UIButton, CGFloat)] = []
    private var arrowLeftBtn: UIButton!
    private var arrowUpBtn: UIButton!
    private var arrowDownBtn: UIButton!
    private var arrowRightBtn: UIButton!

    private func rebuildKeys() {
        stopRepeat()
        keyboardContainer.subviews.forEach { $0.removeFromSuperview() }
        keyButtons.removeAll()
        rowButtonGroups = LaptopKeyboardLayout.topRows.map { row in
            row.map { (makeKeyButton($0), $0.weight) }
        }
        bottomLeadingButtons = LaptopKeyboardLayout.bottomRowLeading(windowsStyle: windowsStyle).map {
            (makeKeyButton($0), $0.weight)
        }
        arrowLeftBtn = makeKeyButton(LaptopKeyboardLayout.arrowLeft)
        arrowUpBtn = makeKeyButton(LaptopKeyboardLayout.arrowUp)
        arrowDownBtn = makeKeyButton(LaptopKeyboardLayout.arrowDown)
        arrowRightBtn = makeKeyButton(LaptopKeyboardLayout.arrowRight)
        for b in [arrowLeftBtn!, arrowUpBtn!, arrowDownBtn!, arrowRightBtn!] {
            b.titleLabel?.font = .systemFont(ofSize: 11, weight: .semibold)
        }
        refreshKeyAppearance()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0 else { return }

        divider.frame = CGRect(x: 0, y: 0, width: w, height: 1)

        let sidePad: CGFloat = max(8, min(14, w * 0.02))
        let topPad: CGFloat = 8
        let bottomSafe = max(safeAreaInsets.bottom, 8)
        let deckGap: CGFloat = 10
        let availH = max(0, h - topPad - bottomSafe - deckGap)

        // MacBook proportion: keyboard ~54% of bottom half, trackpad ~46%.
        let kbH = min(max(availH * 0.54, min(175, availH * 0.62)), min(260, availH * 0.64))
        let kbW = max(0, w - sidePad * 2)
        keyboardContainer.frame = CGRect(x: sidePad, y: topPad, width: kbW, height: kbH)

        let tpY = keyboardContainer.frame.maxY + deckGap
        let tpH = max(44, h - tpY - bottomSafe)
        let tpSidePad = sidePad + max(0, (kbW - min(kbW, 440)) * 0.25)
        trackpadView.frame = CGRect(x: tpSidePad, y: tpY, width: max(0, w - tpSidePad * 2), height: tpH)
        trackpadHint.frame = CGRect(x: 0, y: tpH - 22, width: trackpadView.bounds.width, height: 16)

        layoutKeyRows(width: kbW, height: kbH)
    }

    private func layoutKeyRows(width: CGFloat, height: CGFloat) {
        let gap: CGFloat = width < 420 ? 3 : 5
        let rows = 5
        let rowH = max(20, (height - gap * CGFloat(rows - 1)) / CGFloat(rows))

        for (r, items) in rowButtonGroups.enumerated() {
            let y = CGFloat(r) * (rowH + gap)
            let totalWeight = items.reduce(CGFloat(0)) { $0 + $1.1 }
            let usableW = max(0, width - gap * CGFloat(items.count - 1))
            var x: CGFloat = 0
            for (idx, item) in items.enumerated() {
                let kw = idx == items.count - 1 ? max(0, width - x) : (usableW * (item.1 / totalWeight)).rounded()
                item.0.frame = CGRect(x: x, y: y, width: kw, height: rowH)
                x += kw + gap
            }
        }

        // Row 4: leading modifiers + space + right modifier + inverted-T arrows (3 slots).
        let y4 = CGFloat(4) * (rowH + gap)
        let arrowClusterWeight: CGFloat = 3.0
        let totalWeight = bottomLeadingButtons.reduce(CGFloat(0)) { $0 + $1.1 } + arrowClusterWeight
        let slotCount = bottomLeadingButtons.count + 3
        let usableW = max(0, width - gap * CGFloat(slotCount - 1))
        var x: CGFloat = 0
        for item in bottomLeadingButtons {
            let kw = (usableW * (item.1 / totalWeight)).rounded()
            item.0.frame = CGRect(x: x, y: y4, width: kw, height: rowH)
            x += kw + gap
        }
        let arrowW = max(16, (usableW * (1.0 / totalWeight)).rounded())
        let halfH = max(10, ((rowH - 2) / 2).rounded())
        arrowLeftBtn.frame = CGRect(x: x, y: y4 + rowH - halfH, width: arrowW, height: halfH)
        x += arrowW + gap
        arrowUpBtn.frame = CGRect(x: x, y: y4, width: arrowW, height: halfH)
        arrowDownBtn.frame = CGRect(x: x, y: y4 + rowH - halfH, width: arrowW, height: halfH)
        x += arrowW + gap
        arrowRightBtn.frame = CGRect(x: x, y: y4 + rowH - halfH, width: max(arrowW, width - x), height: halfH)
    }

    // MARK: key interaction

    private func keyFor(_ button: UIButton) -> LaptopKey? {
        keyButtons.first { $0.0 === button }?.1
    }

    @objc private func keyTouchDown(_ sender: UIButton) {
        guard let key = keyFor(sender) else { return }
        if key.isModifier {
            heldModifiers.insert(key.keysym)
            chordUsed.remove(key.keysym)
            refreshKeyAppearance()
            return
        }
        sender.backgroundColor = UIColor(white: 0.36, alpha: 1)
        fireKey(key)
        if key.repeats { startRepeat(key) }
    }

    @objc private func keyTouchUp(_ sender: UIButton) {
        guard let key = keyFor(sender) else { return }
        if key.isModifier {
            heldModifiers.remove(key.keysym)
            if chordUsed.remove(key.keysym) != nil {
                stickyModifiers.remove(key.keysym)
            } else {
                // Plain tap on modifier toggles sticky state.
                if stickyModifiers.contains(key.keysym) {
                    stickyModifiers.remove(key.keysym)
                } else {
                    stickyModifiers.insert(key.keysym)
                }
            }
            refreshKeyAppearance()
            return
        }
        if repeatingKey == key { stopRepeat() }
        refreshKeyAppearance()
    }

    private func fireKey(_ key: LaptopKey) {
        let mods = activeModifiers
        let resolved = LaptopKeyboardLayout.resolveTap(key: key, activeModifiers: mods)
        delegate?.laptopDeckKeyTap(modifiers: resolved.modifiers, keysym: resolved.keysym)
        // Mark any held modifiers as used in a chord, and clear one-shot sticky modifiers.
        for m in heldModifiers { chordUsed.insert(m) }
        if !stickyModifiers.isEmpty {
            stickyModifiers.removeAll()
            refreshKeyAppearance()
        }
    }

    private func startRepeat(_ key: LaptopKey) {
        stopRepeat()
        repeatingKey = key
        let first = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
            guard let self, let k = self.repeatingKey else { return }
            self.fireKey(k)
            let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                guard let self, let k = self.repeatingKey else { return }
                self.fireKey(k)
            }
            t.tolerance = 0.01
            RunLoop.main.add(t, forMode: .common)
            self.repeatTimer = t
        }
        RunLoop.main.add(first, forMode: .common)
        repeatTimer = first
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        repeatingKey = nil
    }

    private func refreshKeyAppearance() {
        let mods = activeModifiers
        let shiftOn = mods.contains(LaptopKeyboardLayout.shiftSym)
        for (btn, key) in keyButtons {
            if key.isModifier {
                let on = mods.contains(key.keysym)
                btn.backgroundColor = on ? .systemBlue : UIColor(white: 0.155, alpha: 1)
                btn.setTitle(key.label, for: .normal)
            } else {
                btn.backgroundColor = key.isSpecial ? UIColor(white: 0.155, alpha: 1) : UIColor(white: 0.21, alpha: 1)
                let title = (shiftOn ? key.shiftedLabel : nil) ?? key.label
                btn.setTitle(title, for: .normal)
            }
        }
    }

    // MARK: trackpad gestures

    private func setupTrackpadGestures() {
        let direct = [NSNumber(value: UITouch.TouchType.direct.rawValue)]

        let tap2 = UITapGestureRecognizer(target: self, action: #selector(tpTap2))
        tap2.numberOfTouchesRequired = 2

        let tap1 = UITapGestureRecognizer(target: self, action: #selector(tpTap1))

        let long = UILongPressGestureRecognizer(target: self, action: #selector(tpLong(_:)))
        long.minimumPressDuration = 0.35

        let pan1 = UIPanGestureRecognizer(target: self, action: #selector(tpPan1(_:)))
        pan1.maximumNumberOfTouches = 1

        let pan2 = UIPanGestureRecognizer(target: self, action: #selector(tpPan2(_:)))
        pan2.minimumNumberOfTouches = 2
        pan2.maximumNumberOfTouches = 2

        for g in [tap1, tap2, long, pan1, pan2] as [UIGestureRecognizer] {
            g.allowedTouchTypes = direct
            g.delegate = self
            trackpadView.addGestureRecognizer(g)
        }
    }

    @objc private func tpTap1() {
        delegate?.laptopDeckTrackpadClick(button: 1)
    }

    @objc private func tpTap2() {
        delegate?.laptopDeckTrackpadClick(button: 3)
    }

    @objc private func tpLong(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            lastLongPoint = g.location(in: trackpadView)
            delegate?.laptopDeckTrackpadButton(1, down: true)
        case .changed:
            let p = g.location(in: trackpadView)
            delegate?.laptopDeckTrackpadMove(CGPoint(x: p.x - lastLongPoint.x, y: p.y - lastLongPoint.y))
            lastLongPoint = p
        case .ended, .cancelled, .failed:
            delegate?.laptopDeckTrackpadButton(1, down: false)
        default:
            break
        }
    }

    @objc private func tpPan1(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: trackpadView)
        g.setTranslation(.zero, in: trackpadView)
        if t != .zero { delegate?.laptopDeckTrackpadMove(t) }
    }

    @objc private func tpPan2(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: trackpadView)
        g.setTranslation(.zero, in: trackpadView)
        if g.state == .changed {
            delegate?.laptopDeckTrackpadScroll(t)
        }
        if g.state == .ended || g.state == .cancelled {
            delegate?.laptopDeckTrackpadScrollEnd()
        }
    }
}
#endif
