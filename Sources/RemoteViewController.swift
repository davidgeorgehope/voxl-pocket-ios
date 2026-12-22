import GameController
import UIKit

/// Full-screen remote desktop: video, cursor, touch/pointer/keyboard input.
final class RemoteViewController: UIViewController, SessionDelegate, UIGestureRecognizerDelegate, UIPointerInteractionDelegate, ExternalDisplayDelegate, LaptopDeckDelegate, WindowPickerDelegate {
    private let session: Session
    private let desk = UIView()            // bounds = desktop pixels, scaled by transform
    private let cursorLayer = CALayer()
    private let status = UILabel()
    private let monitorHint = UILabel()
    private let keyInput = KeyInput()
    private let modeButton = UIButton(type: .system)
    private let scrollButton = UIButton(type: .system)
    private let displayButton = UIButton(type: .system)
    private let densityButton = UIButton(type: .system)
    private let shortcutButton = UIButton(type: .system)
    private let audioButton = UIButton(type: .system)
    private var audioAvailable = false
    /// Host cursor: the host draws its own cursor into the video ("hc,1"), for a mouse or
    /// trackpad paired with the PC itself. Shown only when the host offers it.
    private let hostCursorButton = UIButton(type: .system)
    private var hostCursorOn = false
    /// Single-app window mode (--window-mode): shown only when the host advertises hello.windows.
    private let windowButton = UIButton(type: .system)
    private var windowMode = WindowModeState()
    private var remoteWindows: [RemoteWindow] = []
    private weak var windowPicker: WindowPickerViewController?
    /// Fill Password (key.fill): shown only when the host advertises hello.fillPassword.
    private let fillPasswordButton = UIButton(type: .system)
    private var fillPasswordAvailable = false
    private let dictationButton = UIButton(type: .system)
    private let micButton = UIButton(type: .system)
    private let dictation = DictationController()
    private let micStreamer = MicStreamer()
    private var sessionWritable = false
    private var micAvailable = false
    private var micDeviceName: String?
    /// Set by a long-press so the touch-up that ends it doesn't also fill.
    private var fillPasswordLongPressHandled = false
    private let laptopButton = UIButton(type: .system)
    private let foldObserver = FoldObserver()
    private let laptopDeck = LaptopDeckView()
    private var laptopSplit: LaptopMode.SplitGeometry = .inactive
    /// The host can make a virtual display of this screen's size (voxl --virtual-display).
    private var vdAvailable = false
    private var lastVd = ""
    private var lastVdAt = Date.distantPast

    private var W: CGFloat = 0, H: CGFloat = 0
    private var resizeScale: Double?
    private var lastSz = ""
    private var display = 0
    private var ownSize: [Int: String] = [:] // display -> its size before we resized it
    private var resized: Set<Int> = []       // displays this view changed
    private let kbGuide = UIView()           // follows the keyboard's top edge
    /// Points at the bottom hidden by the soft keyboard and key bar. The desktop may then be
    /// moved up by that much (pinch-pan), and is moved to keep the pointer in sight.
    private var covered: CGFloat = 0
    private var keyboardUp = false
    private var laidOutSize = CGSize.zero
    private var resizeTimer: Timer?
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var cursor = CGPoint.zero      // desktop pixels
    private var hotspot = CGPoint.zero
    private var lastMove = ""
    /// Trackpad (relative) vs Direct Touch on the stream canvas; persisted across sessions.
    private var trackpad = RemoteInputMode.load().isTrackpad
    private var pinching = false
    private var scrollAcc = CGPoint.zero
    private var heldKeys: [Int: Int] = [:] // HID usage -> keysym sent on press
    private var pointerButtons: [ObjectIdentifier: Int] = [:]
    private var hostOS: String?
    private var densityBeforeMonitor: Int?
    private var restoreTouchOnUnplug = false
    private var repeatTimer: Timer?
    private var repeatingSym: Int?
    private var mouseObservers: [NSObjectProtocol] = []

    // ponytail: fixed trackpad gain; add acceleration curve if long moves feel slow.
    private let trackpadGain: CGFloat = 1.5

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var canBecomeFirstResponder: Bool { true }
    override var prefersPointerLocked: Bool { ExternalDisplay.isActive }

    init(host: Host) {
        session = Session(host: host)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.addSubview(desk)
        cursorLayer.anchorPoint = .zero
        cursorLayer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]
        cursorLayer.zPosition = 1
        desk.layer.addSublayer(cursorLayer)
        desk.isUserInteractionEnabled = false

        status.textColor = .white
        status.font = .systemFont(ofSize: 17, weight: .medium)
        status.textAlignment = .center
        status.isUserInteractionEnabled = true
        status.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(statusTapped)))
        status.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(status)

        monitorHint.text = "Desktop is on the monitor\nUse this screen as a trackpad"
        monitorHint.textColor = UIColor(white: 1, alpha: 0.8)
        monitorHint.font = .systemFont(ofSize: 17, weight: .medium)
        monitorHint.textAlignment = .center
        monitorHint.numberOfLines = 0
        monitorHint.isHidden = true
        monitorHint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(monitorHint)

        keyInput.owner = self
        view.addSubview(keyInput)
        kbGuide.isHidden = true
        kbGuide.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(kbGuide)

        let backButton = chromeButton("chevron.left", #selector(goBack))
        backButton.accessibilityLabel = "Hosts"
        let kbButton = chromeButton("keyboard", #selector(toggleKeyboard))
        updateModeButton()
        styleChrome(modeButton)
        scrollButton.showsMenuAsPrimaryAction = true
        styleChrome(scrollButton)
        updateScrollMenu()
        displayButton.setImage(UIImage(systemName: "display.2"), for: .normal)
        displayButton.accessibilityLabel = "Display"
        displayButton.showsMenuAsPrimaryAction = true
        displayButton.isHidden = true
        styleChrome(displayButton)
        densityButton.setImage(UIImage(systemName: "textformat.size"), for: .normal)
        densityButton.accessibilityLabel = "Text size"
        densityButton.showsMenuAsPrimaryAction = true
        styleChrome(densityButton)
        updateDensityMenu()
        shortcutButton.setImage(UIImage(systemName: "command"), for: .normal)
        shortcutButton.accessibilityLabel = "Command key"
        shortcutButton.showsMenuAsPrimaryAction = true
        styleChrome(shortcutButton)
        updateShortcutMenu()
        audioButton.addTarget(self, action: #selector(toggleAudio), for: .touchUpInside)
        styleChrome(audioButton)
        audioButton.isHidden = true
        updateAudioButton()
        dictationButton.addTarget(self, action: #selector(toggleDictation), for: .touchUpInside)
        styleChrome(dictationButton)
        dictationButton.isHidden = true
        updateDictationButton()
        micButton.addTarget(self, action: #selector(toggleMic), for: .touchUpInside)
        styleChrome(micButton)
        micButton.isHidden = true
        updateMicButton()
        wireDictationAndMic()
        hostCursorButton.addTarget(self, action: #selector(toggleHostCursor), for: .touchUpInside)
        styleChrome(hostCursorButton)
        hostCursorButton.isHidden = true
        updateHostCursorButton()
        windowButton.addTarget(self, action: #selector(openWindowPicker), for: .touchUpInside)
        styleChrome(windowButton)
        windowButton.isHidden = true
        updateWindowButton()
        setupFillPasswordButton()
        laptopButton.showsMenuAsPrimaryAction = true
        styleChrome(laptopButton)
        updateLaptopMenu()

        laptopDeck.delegate = self
        laptopDeck.isHidden = true
        view.addSubview(laptopDeck)

        let stack = UIStackView(arrangedSubviews: [backButton, displayButton, windowButton, fillPasswordButton, densityButton, shortcutButton, audioButton, dictationButton, micButton, hostCursorButton, laptopButton, kbButton, scrollButton, modeButton])
        chromeStack = stack
        sidebarButtons = [(displayButton, "Display"), (windowButton, "Window"), (densityButton, "Text size"), (shortcutButton, "Command key"),
                          (audioButton, "Audio"), (dictationButton, "Dictation"), (micButton, "Live Mic"), (fillPasswordButton, "Fill Password"), (hostCursorButton, "PC cursor"), (laptopButton, "Laptop mode"), (kbButton, "Keyboard"), (scrollButton, "Scrolling"), (modeButton, "Input mode")]
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            status.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            monitorHint.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            monitorHint.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            monitorHint.leadingAnchor.constraint(greaterThanOrEqualTo: view.layoutMarginsGuide.leadingAnchor),
            monitorHint.trailingAnchor.constraint(lessThanOrEqualTo: view.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            kbGuide.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            kbGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            kbGuide.widthAnchor.constraint(equalToConstant: 1),
            kbGuide.heightAnchor.constraint(equalToConstant: 1),
        ])

        setupGestures()
        view.addInteraction(UIPointerInteraction(delegate: self))
        setupMouse()
        foldObserver.attach(to: view) { [weak self] in
            self?.view.setNeedsLayout()
        }

        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                self?.releaseAll()
                self?.restoreKeyboardShapeNow()
                self?.session.stop()
            },
            // Keys held when another app took focus never come up.
            nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.releaseAll()
            },
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                self?.session.start()
            },
        ]

        ExternalDisplay.delegate = self
        session.delegate = self
        session.start()
        if let w = ExternalDisplay.window { externalDisplayDidConnect(w) }
        duoObserveLayout()
        observers.append(NotificationCenter.default.addObserver(forName: LaptopMode.changed, object: nil, queue: .main) { [weak self] _ in
            self?.updateLaptopMenu()
            self?.view.setNeedsLayout()
        })
        for name in [UIResponder.keyboardWillShowNotification, UIResponder.keyboardWillHideNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                guard let self else { return }
                self.keyboardUp = n.name == UIResponder.keyboardWillShowNotification
                self.view.setNeedsLayout()
                self.view.layoutIfNeeded()
            })
        }
        // Simulator check: VOXL_SHOW_KEYBOARD=1 opens the soft keyboard after connecting.
        if ProcessInfo.processInfo.environment["VOXL_SHOW_KEYBOARD"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                self?.keyInput.becomeFirstResponder()
                self?.view.setNeedsLayout()
            }
        }
    }

    /// Portrait with the soft keyboard up: the desktop fills the height above the keyboard
    /// (top of the view down to the key bar) instead of being centred with black bands.
    private var keyboardPortrait: Bool {
        !laptopActive && covered > 0 && view.bounds.height >= view.bounds.width && !ExternalDisplay.isActive
    }

    /// Half-folded (or manually forced) laptop mode: desktop on the top half, custom deck below.
    private var laptopActive: Bool {
        laptopSplit.active && !ExternalDisplay.isActive
    }

    /// Either laptop mode or portrait soft keyboard: desktop occupies the upper area.
    private var splitTopMode: Bool {
        laptopActive || keyboardPortrait
    }

    /// Bottom Y coordinate of the upper desktop area.
    private var splitTopBottomY: CGFloat {
        laptopActive ? laptopSplit.topHeight : kbGuide.frame.maxY
    }

    /// Usable height of the upper desktop area below the top safe area.
    private var splitTopHeight: CGFloat {
        max(1, splitTopBottomY - view.safeAreaInsets.top)
    }

    private var observers: [NSObjectProtocol] = []
    private var chromeStack: UIStackView?
    private var sidebarButtons: [(UIButton, String)] = []
    deinit {
        stopRepeat()
        if ExternalDisplay.delegate === self { ExternalDisplay.delegate = nil }
        observers.forEach(NotificationCenter.default.removeObserver)
        mouseObservers.forEach(NotificationCenter.default.removeObserver)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        // The back-swipe would fight edge drags on the desktop; the chevron goes back.
        navigationController?.interactivePopGestureRecognizer?.isEnabled = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        ExternalDisplay.delegate = self
        setNeedsUpdateOfPrefersPointerLocked()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        stopRepeat()
        stopDictationAndMic()
        laptopDeck.resetState()
        LaptopMode.isSessionActive = false
        releaseAll()
        restoreKeyboardShapeNow()
        if desk.superview !== view { desk.removeFromSuperview() }
        if ExternalDisplay.delegate === self { ExternalDisplay.delegate = nil }
        session.close()
    }

    @objc private func goBack() { navigationController?.popViewController(animated: true) }

    // MARK: density

    /// How much of the Mac fits on screen: 0 = the Mac's own resolution (never resized, so
    /// windows stay put), 1 = Mac points as big as iPad points (large text), 3 = one Mac
    /// pixel per iPad pixel (most space), 2 = halfway. Every session starts at 0. Mac
    /// displays only offer fixed modes, so the host takes the largest that fits the asked size.
    // ponytail: fixed display modes; a virtual display at the exact size (as Jump Desktop does) would fill the screen.
    private var density = 0

    /// Ask the host for a virtual display of exactly this screen (or the monitor) when
    /// it offers one. On by default; persisted.
    private var useVirtual: Bool {
        get { UserDefaults.standard.object(forKey: "virtualDisplay") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "virtualDisplay") }
    }

    private func updateDensityMenu() {
        let names = ["Host's resolution (no change)", "Large", "Medium", "More space (pixel perfect)"]
        var items: [UIMenuElement] = []
        if vdAvailable {
            items.append(UIAction(title: "Fit this screen (virtual display)", subtitle: "A Mac display at this screen's native size",
                                  state: useVirtual ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.useVirtual.toggle()
                if !self.useVirtual { self.session.send("vd,0") }
                self.lastVd = ""
                self.updateDensityMenu()
                self.zoom = 1; self.offset = .zero
                self.layoutDesk()
                self.sendResize()
            })
            if useVirtual {
                densityButton.menu = UIMenu(title: "Text size", children: items)
                return
            }
        }
        densityButton.menu = UIMenu(title: "Text size", children: items + names.indices.map { i in
            UIAction(title: names[i], state: i == density ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.density = i
                self.updateDensityMenu()
                self.zoom = 1; self.offset = .zero
                self.layoutDesk()
                self.sendResize()
            }
        })
    }

    private var shortcutStyle: InputMap.ShortcutStyle {
        get { InputMap.ShortcutStyle(rawValue: UserDefaults.standard.integer(forKey: "shortcutStyle")) ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "shortcutStyle") }
    }

    private var cmdAsCtrl: Bool { InputMap.cmdAsCtrl(style: shortcutStyle, hostOS: hostOS) }

    private func updateShortcutMenu() {
        let style = shortcutStyle
        shortcutButton.menu = UIMenu(title: "Command key", children: InputMap.ShortcutStyle.allCases.map { s in
            UIAction(title: s.title, state: s == style ? .on : .off) { [weak self] _ in
                self?.shortcutStyle = s
                self?.updateShortcutMenu()
                if let self { self.laptopDeck.updateHostOS(windowsStyle: self.cmdAsCtrl) }
            }
        })
    }

    /// Device pixels per point of this screen (2 on Retina iPads).
    private var nativeScale: CGFloat { view.window?.screen.nativeScale ?? traitCollection.displayScale }

    /// The view that currently shows the desktop (the monitor, when there is one).
    private var deskHost: UIView { ExternalDisplay.hostView ?? view }

    private var hostScale: CGFloat { ExternalDisplay.isActive ? ExternalDisplay.screenScale : nativeScale }

    private func updateDisplayMenu(count: Int, current: Int) {
        displayButton.isHidden = count < 2
        displayButton.menu = UIMenu(title: "Show display", children: (0..<count).map { i in
            UIAction(title: i == 0 ? "Display 1 (main)" : "Display \(i + 1)",
                     state: i == current ? .on : .off) { [weak self] _ in
                if i != current { self?.session.send("dp,\(i)") }
            }
        })
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let prevSplit = laptopSplit
        updateLaptopSplit()
        let splitChanged = laptopSplit != prevSplit
        // kbGuide's bottom is pinned to the keyboard layout guide, which sits at the bottom
        // safe area while the keyboard is down; only count the soft keyboard itself.
        let kb = !laptopActive && keyInput.isFirstResponder && keyboardUp ? max(0, view.bounds.height - kbGuide.frame.maxY) : 0
        // Only when the keyboard, laptop split, or window size changed: every layout pass would pull a
        // zoomed-in view back to the pointer and undo pinch and pan.
        let changed = kb != covered || view.bounds.size != laidOutSize || splitChanged
        if (kb > 0) != (covered > 0) || (laptopSplit.active != prevSplit.active) { zoom = 1; offset = .zero }
        covered = kb
        laidOutSize = view.bounds.size
        updateKeyboardShape()
        if !ExternalDisplay.isActive {
            layoutDesk()
            if changed { followCursor() }
        }
        scheduleResize()
        applyDuoChrome()
    }

    private func updateLaptopSplit() {
        let wasActive = laptopActive
        let divs = foldObserver.divisions(in: view)
        laptopSplit = LaptopMode.resolve(
            preference: LaptopMode.preference,
            viewSize: view.bounds.size,
            divisions: divs,
            hinge: foldObserver.hingeState
        )
        let nowActive = laptopActive
        if nowActive != wasActive {
            if nowActive {
                if keyInput.isFirstResponder {
                    keyInput.resignFirstResponder()
                    becomeFirstResponder()
                }
            } else {
                laptopDeck.resetState()
            }
            LaptopMode.isSessionActive = nowActive
            updateLaptopMenu()
        }
        laptopDeck.isHidden = !nowActive
        if nowActive {
            laptopDeck.frame = CGRect(
                x: 0,
                y: laptopSplit.bottomTop,
                width: view.bounds.width,
                height: max(0, view.bounds.height - laptopSplit.bottomTop)
            )
            view.bringSubviewToFront(laptopDeck)
            if let stack = chromeStack { view.bringSubviewToFront(stack) }
        }
    }

    /// Full screen hides the floating toolbar so the desktop gets the whole area.
    private func applyDuoChrome() {
        chromeStack?.isHidden = DuoLayout.fullScreen && !laptopActive
    }

    // MARK: chrome

    private func chromeButton(_ symbol: String, _ action: Selector) -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: symbol), for: .normal)
        b.addTarget(self, action: action, for: .touchUpInside)
        styleChrome(b)
        return b
    }

    private func styleChrome(_ b: UIButton) {
        b.tintColor = .white
        b.backgroundColor = UIColor(white: 0, alpha: 0.45)
        b.layer.cornerRadius = 20
        b.widthAnchor.constraint(equalToConstant: 40).isActive = true
        b.heightAnchor.constraint(equalToConstant: 40).isActive = true
    }

    private var inputMode: RemoteInputMode { trackpad ? .trackpad : .directTouch }

    /// Toolbar / sidebar button: shows the current mode's symbol and opens a menu that
    /// names both modes ("Direct Touch" / "Trackpad").
    private func updateModeButton() {
        let mode = inputMode
        modeButton.setImage(UIImage(systemName: mode.symbolName), for: .normal)
        modeButton.accessibilityLabel = "Input mode"
        modeButton.accessibilityValue = mode.title
        modeButton.showsMenuAsPrimaryAction = true
        modeButton.menu = UIMenu(title: "Input mode: \(mode.title)", children: [
            UIAction(title: "Direct Touch",
                     subtitle: "Tap and drag directly on the Mac screen",
                     image: UIImage(systemName: RemoteInputMode.directTouch.symbolName),
                     state: mode == .directTouch ? .on : .off) { [weak self] _ in
                self?.setInputMode(.directTouch)
            },
            UIAction(title: "Trackpad",
                     subtitle: "Move the pointer relatively; tap to click, two fingers to right-click or scroll",
                     image: UIImage(systemName: RemoteInputMode.trackpad.symbolName),
                     state: mode == .trackpad ? .on : .off) { [weak self] _ in
                self?.setInputMode(.trackpad)
            },
        ])
        laptopDeck.updateInputMode(mode)
    }

    private func setInputMode(_ mode: RemoteInputMode) {
        let wantTrackpad = mode.isTrackpad
        if wantTrackpad != trackpad {
            // Don't leave a button held from a direct-touch drag or trackpad hold-drag.
            button(1, false)
            trackpad = wantTrackpad
        }
        // An explicit choice replaces whatever the external-display override would restore.
        restoreTouchOnUnplug = false
        RemoteInputMode.save(mode)
        updateModeButton()
    }

    private func updateScrollMenu() {
        let on = InputMap.naturalScrolling
        scrollButton.setImage(UIImage(systemName: on ? "arrow.up.and.down" : "arrow.up.and.down.circle"), for: .normal)
        scrollButton.accessibilityLabel = on ? "Natural scrolling" : "Traditional scrolling"
        scrollButton.menu = UIMenu(title: "Scrolling", children: [
            UIAction(title: "Natural scrolling",
                     subtitle: "Content follows your fingers, like a Mac trackpad",
                     state: on ? .on : .off) { [weak self] _ in
                InputMap.naturalScrolling = true
                self?.updateScrollMenu()
            },
            UIAction(title: "Traditional",
                     subtitle: "Opposite direction, like a scrollbar",
                     state: on ? .off : .on) { [weak self] _ in
                InputMap.naturalScrolling = false
                self?.updateScrollMenu()
            },
        ])
    }

    private func updateAudioButton() {
        let on = audioAvailable && session.audioOn
        audioButton.setImage(UIImage(systemName: on ? "speaker.wave.2.fill" : "speaker.slash.fill"), for: .normal)
        audioButton.backgroundColor = on ? UIColor.systemBlue.withAlphaComponent(0.85) : UIColor(white: 0, alpha: 0.45)
        audioButton.accessibilityLabel = on ? "Mute Mac audio" : "Play Mac audio"
    }

    func sessionAudioCapability(available: Bool, codec: String, rate: Int, channels: Int) {
        audioAvailable = available
        audioButton.isHidden = !available
        updateAudioButton()
    }

    @objc private func toggleAudio() {
        guard audioAvailable else { return }
        session.setAudioEnabled(!session.audioOn)
        updateAudioButton()
    }

    // MARK: dictation & live mic

    private func wireDictationAndMic() {
        dictation.onDelta = { [weak self] delta in
            self?.applyDictationDelta(delta)
        }
        dictation.onStateChange = { [weak self] _ in
            self?.updateDictationButton()
        }
        dictation.onError = { [weak self] msg in
            self?.fillPasswordNotice("Dictation", msg)
        }

        micStreamer.onFrame = { [weak self] frame in
            self?.session.sendMicFrame(frame)
        }
        micStreamer.onStateChange = { [weak self] active in
            guard let self else { return }
            if !active && self.session.connected {
                self.session.setMicEnabled(false)
            }
            self.updateMicButton()
        }
        micStreamer.onError = { [weak self] msg in
            guard let self else { return }
            self.session.setMicEnabled(false)
            self.fillPasswordNotice("Live Mic", msg)
        }
    }

    private func applyDictationDelta(_ delta: DictationDelta) {
        guard session.connected, sessionWritable else { return }
        for _ in 0..<delta.backspaces {
            key(0xff08, true); key(0xff08, false)
        }
        for u in delta.insert.unicodeScalars {
            let sym = (u == "\n") ? 0xff0d : RemoteViewController.keysym(for: u)
            key(sym, true); key(sym, false)
        }
    }

    private func updateDictationButton() {
        let on = dictation.isActive
        dictationButton.setImage(UIImage(systemName: "waveform"), for: .normal)
        dictationButton.backgroundColor = on ? UIColor.systemRed.withAlphaComponent(0.85) : UIColor(white: 0, alpha: 0.45)
        dictationButton.accessibilityLabel = on ? "Stop dictation" : "Start dictation"
    }

    private func updateMicButton() {
        let on = micStreamer.isActive
        micButton.setImage(UIImage(systemName: on ? "mic.fill" : "mic.slash.fill"), for: .normal)
        micButton.backgroundColor = on ? UIColor.systemRed.withAlphaComponent(0.85) : UIColor(white: 0, alpha: 0.45)
        if let dev = micDeviceName, !dev.isEmpty {
            micButton.accessibilityLabel = on ? "Stop live mic (\(dev))" : "Start live mic (\(dev))"
        } else {
            micButton.accessibilityLabel = on ? "Stop live mic" : "Start live mic"
        }
    }

    private func stopDictationIfActive() {
        if dictation.isActive {
            dictation.stop()
            updateDictationButton()
        }
    }

    private func stopMicIfActive() {
        if micStreamer.isActive {
            micStreamer.stop()
            session.setMicEnabled(false)
            updateMicButton()
        }
    }

    private func stopDictationAndMic() {
        stopDictationIfActive()
        stopMicIfActive()
    }

    @objc private func toggleDictation() {
        guard session.connected, sessionWritable else { return }
        if dictation.isActive {
            stopDictationIfActive()
        } else {
            stopMicIfActive()
            dictation.start()
        }
    }

    @objc private func toggleMic() {
        guard session.connected, sessionWritable, micAvailable else { return }
        if micStreamer.isActive {
            stopMicIfActive()
        } else {
            stopDictationIfActive()
            if session.setMicEnabled(true) {
                micStreamer.start()
            }
        }
    }

    func sessionMicCapability(available: Bool, codec: String, rate: Int, channels: Int, device: String?, readOnly: Bool) {
        let connectedWritable = session.connected && !readOnly
        sessionWritable = connectedWritable
        micAvailable = available && connectedWritable
        micDeviceName = device
        if !connectedWritable {
            stopDictationIfActive()
        }
        if !micAvailable {
            stopMicIfActive()
        }
        dictationButton.isHidden = !connectedWritable
        micButton.isHidden = !micAvailable
        updateDictationButton()
        updateMicButton()
    }

    func sessionMicState(active: Bool) {
        if !active && micStreamer.isActive {
            micStreamer.stop()
            updateMicButton()
        }
    }

    /// Lit while the host draws its own cursor into the video; our cursor is then
    /// transparent (the host sends a blank one), so only the PC's shows.
    private func updateHostCursorButton() {
        hostCursorButton.setImage(UIImage(systemName: hostCursorOn ? "cursorarrow.rays" : "cursorarrow"), for: .normal)
        hostCursorButton.backgroundColor = hostCursorOn ? UIColor.systemBlue.withAlphaComponent(0.85) : UIColor(white: 0, alpha: 0.45)
        hostCursorButton.accessibilityLabel = hostCursorOn ? "PC cursor on" : "PC cursor off"
        hostCursorButton.accessibilityHint = "Shows the cursor of a mouse or trackpad connected to the PC"
    }

    @objc private func toggleHostCursor() {
        let on = !hostCursorOn
        // The host confirms with a hostCursor message; show the change right away.
        if session.send(on ? "hc,1" : "hc,0") { hostCursorOn = on; updateHostCursorButton() }
    }

    func sessionHostCursor(available: Bool, on: Bool) {
        hostCursorButton.isHidden = !available
        hostCursorOn = available && on
        updateHostCursorButton()
    }

    // MARK: Fill Password (Face ID)

    private func setupFillPasswordButton() {
        fillPasswordButton.setImage(UIImage(systemName: "key.fill"), for: .normal)
        fillPasswordButton.accessibilityLabel = "Fill Password"
        fillPasswordButton.accessibilityHint = "Types the saved Mac password after Face ID. Long-press to change or delete it."
        fillPasswordButton.addTarget(self, action: #selector(fillPasswordTapped), for: .touchUpInside)
        styleChrome(fillPasswordButton)
        fillPasswordButton.isHidden = true
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(fillPasswordLongPressed(_:)))
        fillPasswordButton.addGestureRecognizer(lp)
    }

    func sessionFillPassword(available: Bool) {
        fillPasswordAvailable = available
        fillPasswordButton.isHidden = !available
    }

    private var fillPasswordHost: String { session.host.url }

    @objc private func fillPasswordTapped() {
        if fillPasswordLongPressHandled { fillPasswordLongPressHandled = false; return }
        guard fillPasswordAvailable else { return }
        if FaceIDPasswordStore.hasPassword(for: fillPasswordHost) {
            FaceIDPasswordStore.read(for: fillPasswordHost, reason: "Unlock the Mac password to fill it") { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let pw):
                    if !self.session.sendFillPassword(pw) { self.fillPasswordNotice("Not connected", "The password wasn't sent.") }
                case .failure(let e):
                    if case FaceIDPasswordStore.StoreError.cancelled = e { return }
                    self.fillPasswordNotice("Couldn't read the saved password", e.localizedDescription)
                }
            }
        } else {
            promptSaveMacPassword(fillAfter: true)
        }
    }

    @objc private func fillPasswordLongPressed(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, fillPasswordAvailable else { return }
        fillPasswordLongPressHandled = true
        let saved = FaceIDPasswordStore.hasPassword(for: fillPasswordHost)
        let sheet = UIAlertController(title: "Fill Password", message: saved ? "A Mac password is saved for this host, protected by Face ID." : "No Mac password is saved for this host yet.", preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: saved ? "Update saved Mac password" : "Save Mac password", style: .default) { [weak self] _ in
            self?.promptSaveMacPassword(fillAfter: false)
        })
        if saved {
            sheet.addAction(UIAlertAction(title: "Delete saved Mac password", style: .destructive) { [weak self] _ in
                guard let self else { return }
                FaceIDPasswordStore.delete(for: self.fillPasswordHost)
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = fillPasswordButton
        sheet.popoverPresentationController?.sourceRect = fillPasswordButton.bounds
        present(sheet, animated: true)
    }

    /// Secure text field to save the Mac login password in the Face ID Keychain.
    private func promptSaveMacPassword(fillAfter: Bool) {
        let a = UIAlertController(title: "Save Mac password",
                                  message: "Stored on this iPhone in the Keychain, unlocked only by Face ID. Filling types it on the Mac without pressing Return.",
                                  preferredStyle: .alert)
        a.addTextField { tf in
            tf.isSecureTextEntry = true
            tf.placeholder = "Mac login password"
            tf.textContentType = .password
            tf.autocorrectionType = .no
            tf.autocapitalizationType = .none
        }
        let save: (Bool) -> Void = { [weak self, weak a] fill in
            guard let self, let pw = a?.textFields?.first?.text, !FillPasswordProtocol.stripLineBreaks(pw).isEmpty else { return }
            do {
                try FaceIDPasswordStore.save(pw, for: self.fillPasswordHost)
            } catch {
                self.fillPasswordNotice("Couldn't save the password", error.localizedDescription)
                return
            }
            if fill, !self.session.sendFillPassword(pw) { self.fillPasswordNotice("Not connected", "The password was saved but not sent.") }
        }
        if fillAfter {
            a.addAction(UIAlertAction(title: "Save & Fill", style: .default) { _ in save(true) })
        }
        a.addAction(UIAlertAction(title: "Save", style: .default) { _ in save(false) })
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(a, animated: true)
    }

    private func fillPasswordNotice(_ title: String, _ msg: String) {
        let a = UIAlertController(title: title, message: msg, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        present(a, animated: true)
    }

    // MARK: single-app window mode

    private func updateWindowButton() {
        windowButton.setImage(UIImage(systemName: windowMode.active ? "macwindow.badge.plus" : "macwindow"), for: .normal)
        windowButton.tintColor = windowMode.active ? .systemBlue : .white
        windowButton.accessibilityLabel = "Window"
        windowButton.accessibilityValue = windowMode.active
            ? (windowMode.follow ? "Follow active window" : (windowMode.app.isEmpty ? windowMode.title : windowMode.app))
            : "Full desktop"
    }

    @objc private func openWindowPicker() {
        guard windowMode.available else { return }
        session.send(WindowModeProtocol.commandList())
        let picker = WindowPickerViewController(state: windowMode, windows: remoteWindows)
        picker.delegate = self
        windowPicker = picker
        let nav = UINavigationController(rootViewController: picker)
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    private func currentWindowResizeTarget() -> (Int, Int) {
        let wPt = Double(deskHost.bounds.width)
        let hPt = Double(splitTopMode ? splitTopHeight : deskHost.bounds.height)
        return WindowModeProtocol.targetViewportSize(widthPoints: wPt, heightPoints: hPt, scale: Double(hostScale))
    }

    private func sendWindowAutoResizeIfNeeded() {
        guard windowMode.available, windowMode.autoResize, windowMode.axTrusted else { return }
        let (tw, th) = currentWindowResizeTarget()
        session.send(WindowModeProtocol.commandResize(on: true, width: tw, height: th))
    }

    func sessionWindowCapability(available: Bool, ax: Bool) {
        if !available {
            windowMode.resetForDisconnect()
            remoteWindows = []
        } else {
            windowMode.available = true
            windowMode.axTrusted = ax
        }
        windowButton.isHidden = !windowMode.available
        updateWindowButton()
        windowPicker?.update(state: windowMode, windows: remoteWindows)
    }

    func sessionWindowsList(_ windows: [RemoteWindow], ax: Bool) {
        windowMode.axTrusted = ax
        remoteWindows = windows
        windowPicker?.update(state: windowMode, windows: remoteWindows)
    }

    func sessionWindowMode(_ json: [String: Any], stripes: [Stripe]?) {
        windowMode = WindowModeProtocol.parseWinState(json, current: windowMode)
        updateWindowButton()
        windowPicker?.update(state: windowMode, windows: remoteWindows)
        guard windowMode.active, let stripes, windowMode.width > 0, windowMode.height > 0 else { return }
        W = CGFloat(windowMode.width)
        H = CGFloat(windowMode.height)
        for s in stripes { desk.layer.insertSublayer(s.layer, below: cursorLayer) }
        zoom = 1
        offset = .zero
        lastMove = ""
        cursor = CGPoint(x: min(cursor.x, max(0, W - 1)), y: min(cursor.y, max(0, H - 1)))
        attachDesk()
        layoutDesk()
        placeCursor()
    }

    func windowPickerDidRequestRefresh() {
        session.send(WindowModeProtocol.commandList())
    }

    func windowPickerDidSelectFollow() {
        sendWindowAutoResizeIfNeeded()
        session.send(WindowModeProtocol.commandFollow())
    }

    func windowPickerDidSelectWindow(_ id: Int) {
        sendWindowAutoResizeIfNeeded()
        session.send(WindowModeProtocol.commandPin(id))
    }

    func windowPickerDidSelectFullDesktop() {
        session.send(WindowModeProtocol.commandExit())
    }

    func windowPickerDidToggleAutoResize(_ on: Bool) {
        windowMode.autoResize = on
        let (tw, th) = currentWindowResizeTarget()
        session.send(WindowModeProtocol.commandResize(on: on, width: tw, height: th))
        windowPicker?.update(state: windowMode, windows: remoteWindows)
    }

    private func updateLaptopMenu() {
        let pref = LaptopMode.preference
        laptopButton.setImage(UIImage(systemName: "laptopcomputer"), for: .normal)
        laptopButton.tintColor = laptopActive ? .systemBlue : .white
        laptopButton.accessibilityLabel = "Laptop mode"
        laptopButton.accessibilityValue = laptopActive ? "On (\(pref.title))" : pref.title
        let deck = laptopDeck.deckLayout
        let layoutMenu = UIMenu(title: "Bottom half", options: .displayInline, children: LaptopDeckLayout.allCases.map { l in
            UIAction(title: l.title, state: l == deck ? .on : .off) { [weak self] _ in
                self?.setLaptopDeckLayout(l)
            }
        })
        laptopButton.menu = UIMenu(title: "Laptop mode", children: LaptopMode.Preference.allCases.map { p in
            UIAction(title: p.title, state: p == pref ? .on : .off) { [weak self] _ in
                LaptopMode.preference = p
                self?.updateLaptopMenu()
                self?.view.setNeedsLayout()
            }
        } + [layoutMenu])
    }

    @objc private func toggleKeyboard() {
        if laptopActive { return }
        if keyInput.isFirstResponder { keyInput.resignFirstResponder(); becomeFirstResponder() }
        else { keyInput.becomeFirstResponder() }
        view.setNeedsLayout() // covered depends on which responder is first
    }

    @objc private func statusTapped() { if !session.connected { session.start() } }

    // MARK: SessionDelegate

    func sessionHello(width: Int, height: Int, stripes: [Stripe], resizeScale: Double?, displays: Int, display: Int, os: String?) {
        updateDisplayMenu(count: displays, current: display)
        self.display = display
        self.hostOS = os
        updateShortcutMenu()
        laptopDeck.updateHostOS(windowsStyle: cmdAsCtrl)
        windowMode.resetForDesktop()
        updateWindowButton()
        if ownSize[display] == nil { ownSize[display] = "\(width),\(height)" } // first hello: before we resized it
        W = CGFloat(width); H = CGFloat(height)
        for s in stripes { desk.layer.insertSublayer(s.layer, below: cursorLayer) }
        self.resizeScale = resizeScale
        lastSz = ""
        // Reconnected while the keyboard or laptop split is up: reshape again once the host is known.
        if splitTopMode, canResizeHost, !kbShapeActive { scheduleKeyboardShape(true) }
        if kbShapeActive { refineKeyboardShape() }
        lastMove = ""
        cursor = CGPoint(x: min(cursor.x, W - 1), y: min(cursor.y, H - 1))
        attachDesk()
        layoutDesk()
        placeCursor()
        sendResize()
    }

    func sessionVirtualDisplay(available: Bool, active: Bool) {
        let changed = available != vdAvailable
        vdAvailable = available
        if changed { updateDensityMenu() }
        // The host has none (new connection, or it went away): ask again, but not in a
        // tight loop if the host can't make one.
        if available, useVirtual, !active, Date().timeIntervalSince(lastVdAt) > 5 { lastVd = "" }
        sendResize()
    }

    /// Asks for a virtual display at this screen's native pixels: the monitor's when one
    /// is connected (HiDPI above 2560 pixels wide, like a 4K panel at "looks like 1080p"),
    /// otherwise the phone's at 2x. Turning it off sends "vd,0" (back to the Mac's screen).
    private func sendVirtualDisplay() {
        let key: String
        if ExternalDisplay.isActive {
            guard let px = ExternalDisplay.nativePixels() else { return }
            key = "\(px.0),\(px.1),\(px.0 > 2560 ? 2 : 1)"
        } else {
            let vh = laptopActive ? splitTopHeight : view.bounds.height
            guard view.bounds.width > 0, vh > 0 else { return }
            let px = InputMap.nativePixels(widthPoints: view.bounds.width, heightPoints: vh, scale: nativeScale)
            key = "\(px.0),\(px.1),2"
        }
        guard key != lastVd else { return }
        if session.send("vd,\(key)") { lastVd = key; lastVdAt = Date() }
    }

    func sessionCursor(_ image: CGImage?, hotspot: CGPoint) {
        cursorLayer.contents = image
        if let image { cursorLayer.bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height) }
        self.hotspot = hotspot
        placeCursor()
    }

    func sessionAuthFailed() { navigationController?.popViewController(animated: true) }

    func sessionState(_ text: String?) {
        status.text = text
        // The monitor hint takes the centre of the phone when the desktop is on the monitor.
        status.isHidden = text == nil || ExternalDisplay.isActive
    }

    // MARK: external display

    func externalDisplayDidConnect(_ window: UIWindow) {
        if densityBeforeMonitor == nil { densityBeforeMonitor = density }
        if density == 0 {
            density = 3
            updateDensityMenu()
        }
        if !trackpad {
            restoreTouchOnUnplug = true
            trackpad = true
            updateModeButton()
        }
        zoom = 1
        offset = .zero
        attachDesk()
        layoutDesk()
        placeCursor()
        setNeedsUpdateOfPrefersPointerLocked()
        sendResize()
    }

    func externalDisplayDidDisconnect() {
        if let d = densityBeforeMonitor {
            density = d
            densityBeforeMonitor = nil
            updateDensityMenu()
        }
        if restoreTouchOnUnplug {
            trackpad = false
            restoreTouchOnUnplug = false
            updateModeButton()
        }
        zoom = 1
        offset = .zero
        attachDesk()
        layoutDesk()
        placeCursor()
        followCursor()
        setNeedsUpdateOfPrefersPointerLocked()
        lastSz = ""
        sendResize()
    }

    func externalDisplayDidLayout(_ window: UIWindow) {
        layoutDesk()
        scheduleResize()
    }

    /// Puts the desktop on the monitor when one is connected, or back on the phone.
    private func attachDesk() {
        let host = deskHost
        if desk.superview !== host { host.insertSubview(desk, at: 0) }
        monitorHint.isHidden = !ExternalDisplay.isActive
        if ExternalDisplay.isActive { status.isHidden = true }
        else if status.text == nil { status.isHidden = true }
        else { status.isHidden = false }
    }

    // MARK: geometry

    /// Points per desktop pixel at zoom 1. When the desktop fits and stretching it would
    /// gain little, it is shown 1:1 (one desktop pixel per device pixel) so text stays
    /// sharp, with a thin border, instead of being scaled a few percent and blurred.
    private var fit: CGFloat {
        guard W > 0, H > 0 else { return 1 }
        let b = deskHost.bounds
        if splitTopMode {
            // Whole desktop inside the top area (above keyboard or fold; aspect fit, never cropped).
            // When the host supports resize it has been reshaped to this area, so this fills it.
            return min(b.width / W, max(1, splitTopHeight) / H)
        }
        if windowMode.active {
            return min(b.width / W, b.height / H)
        }
        if DuoLayout.fillsArea(windowSize: DuoLayout.windowSize(of: view)), !ExternalDisplay.isActive {
            return max(b.width / W, b.height / H)
        }
        let stretch = min(b.width / W, b.height / H)
        let exact = 1 / hostScale
        return exact <= stretch && stretch / exact < 1.25 ? exact : stretch
    }

    /// Smallest zoom: 1 normally; with the keyboard up in portrait, down to the whole
    /// desktop fitting the width (aspect fit), so pinching back to fit still works.
    private var minZoom: CGFloat { 1 }

    /// Height of the view above the soft keyboard (and its key bar), below the top safe area.
    private var keyboardAreaHeight: CGFloat { kbGuide.frame.maxY - view.safeAreaInsets.top }

    /// Desktop pixels per on-screen point of the surface that currently shows the desktop.
    private var deskPerPt: CGFloat { 1 / (fit * zoom) }

    /// Desktop pixels per point of a finger gesture on the phone.
    private var phonePerPt: CGFloat {
        ExternalDisplay.isActive ? W / max(view.bounds.width, 1) : deskPerPt
    }

    private func layoutDesk() {
        guard W > 0 else { return }
        let host = deskHost
        let s = fit * zoom
        let mx = max(0, (W * s - host.bounds.width) / 2), my = max(0, (H * s - host.bounds.height) / 2)
        let cover = ExternalDisplay.isActive ? 0 : covered
        offset.x = min(max(offset.x, -mx), mx)
        // Shift that puts the desktop's top edge at the top safe area.
        let topShift = view.safeAreaInsets.top + H * s / 2 - host.bounds.midY
        if splitTopMode {
            if H * s <= splitTopHeight {
                offset.y = topShift          // fits in the top half: pin to the top
            } else {
                // Zoomed in: keep it covering the top area.
                let top = view.safeAreaInsets.top, bottom = splitTopBottomY
                let lo = bottom - H * s / 2 - host.bounds.midY   // desktop bottom at split line
                let hi = top - H * s / 2 + H * s - host.bounds.midY // desktop top at safe-area top
                offset.y = min(max(offset.y, lo), hi)
            }
        } else {
            offset.y = min(max(offset.y, min(-my, (host.bounds.height - H * s) / 2 - cover)), my)
        }
        desk.transform = .identity
        desk.bounds = CGRect(x: 0, y: 0, width: W, height: H)
        desk.transform = CGAffineTransform(scaleX: s, y: s)
        // Put the desktop's corner on a device pixel, or 1:1 still blurs by half a pixel.
        let n = hostScale, half = CGSize(width: W * s / 2, height: H * s / 2)
        desk.center = CGPoint(x: ((host.bounds.midX + offset.x - half.width) * n).rounded() / n + half.width,
                              y: ((host.bounds.midY + offset.y - half.height) * n).rounded() / n + half.height)
    }

    // MARK: keyboard shape

    /// Portrait with the soft keyboard up, on a host that can resize (--enable-resize):
    /// reshape the remote desktop to the aspect of the area above the keyboard, so the
    /// whole desktop shows there with no black band. Restored when the keyboard hides,
    /// on disconnect and on background. Debounced so quick toggles don't thrash.
    private var kbShapeActive = false
    private var kbShapeWant: String?
    /// The unrefined request for the current keyboard area; a refinement changes kbShapeWant only.
    private var kbShapeBase: String?
    private var kbShapeBefore: String?
    private var kbShapeWasResized = false
    private var kbShapeTimer: Timer?
    private var kbPortraitLast = false

    private var canResizeHost: Bool { resizeScale != nil && !(vdAvailable && useVirtual) && !ExternalDisplay.isActive && !windowMode.active }

    private func updateKeyboardShape() {
        let on = splitTopMode
        if on != kbPortraitLast {
            kbPortraitLast = on
            if canResizeHost || kbShapeActive { scheduleKeyboardShape(on) }
        } else if on, kbShapeActive, let want = keyboardShapeSize(), want != kbShapeBase {
            // Area changed (rotation of the keyboard, split/full screen): follow it.
            scheduleKeyboardShape(true)
        }
    }

    private func scheduleKeyboardShape(_ on: Bool) {
        kbShapeTimer?.invalidate()
        kbShapeTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            self?.applyKeyboardShape(on)
        }
    }

    /// Pixel size with the area's aspect: about 1.25x points x screen scale, long side <= 1600,
    /// both sides at least 480 (voxl's minimum is 640x480 on the short side for some hosts).
    private func keyboardShapeSize() -> String? {
        let wPt = deskHost.bounds.width, hPt = splitTopHeight
        guard wPt > 0, hPt > 0 else { return nil }
        var w = wPt * nativeScale * 1.25, h = hPt * nativeScale * 1.25
        let long = max(w, h)
        if long > 1600 { w *= 1600 / long; h *= 1600 / long }
        let short = min(w, h)
        if short < 480 { w *= 480 / short; h *= 480 / short }
        return "\(Int(w.rounded()) & ~1),\(Int(h.rounded()) & ~1)"
    }

    private func applyKeyboardShape(_ on: Bool) {
        guard on == splitTopMode else { return }   // toggled again meanwhile
        if on {
            guard canResizeHost, let want = keyboardShapeSize() else { return }
            if !kbShapeActive {
                kbShapeTries = 0; kbShapeBest = nil; kbShapePendingRefine = false
                kbShapeBefore = "\(Int(W)),\(Int(H))"
                kbShapeWasResized = resized.contains(display)
            }
            kbShapeActive = true
            kbShapeWant = want
            kbShapeBase = want
            if want != lastSz, session.send("sz,\(want)") {
                lastSz = want
                resized.insert(display)
            }
        } else if kbShapeActive {
            kbShapeActive = false
            kbShapeWant = nil
            if let before = kbShapeBefore, before != lastSz, session.send("sz,\(before)") { lastSz = before }
            if !kbShapeWasResized { resized.remove(display) }
            kbShapeBefore = nil
            lastSz = ""
            scheduleResize()
        }
    }

    /// Windows and Mac hosts snap a request to the largest mode that fits inside it, and
    /// the mode list is not sent to the client. If the mode we got still letterboxes,
    /// tighten the request on the side that limits the fit so the host must pick a mode
    /// closer to the area's aspect. Keep the new mode only if its aspect is closer;
    /// otherwise go back to the previous one. At most two extra tries per keyboard opening.
    private var kbShapeTries = 0
    private var kbShapeBest: (w: Int, h: Int)?
    private var kbShapePendingRefine = false

    private func aspectDistance(_ w: CGFloat, _ h: CGFloat, _ target: CGFloat) -> CGFloat {
        guard w > 0, h > 0, target > 0 else { return .infinity }
        return abs(log((w / h) / target))
    }

    private func refineKeyboardShape() {
        guard splitTopMode, W > 0, H > 0 else { return }
        let aw = deskHost.bounds.width, ah = splitTopHeight
        guard aw > 0, ah > 0 else { return }
        let target = aw / ah
        let cur = (w: Int(W), h: Int(H))
        let dCur = aspectDistance(W, H, target)
        if kbShapePendingRefine, let best = kbShapeBest {
            kbShapePendingRefine = false
            if dCur >= aspectDistance(CGFloat(best.w), CGFloat(best.h), target) - 0.005 {
                // Not closer: return to the best mode so far and stop.
                let back = "\(best.w),\(best.h)"
                kbShapeWant = back
                if back != "\(cur.w),\(cur.h)", session.send("sz,\(back)") { lastSz = back }
                kbShapeTries = 99
                return
            }
        }
        kbShapeBest = cur
        // Within ~3% of the target aspect the remaining band is under ~3% of the area: stop.
        guard dCur > 0.03, kbShapeTries < 2 else { return }
        let fitted = min(aw / W, ah / H)
        let coversW = W * fitted >= aw - 1, coversH = H * fitted >= ah - 1
        if coversW && coversH { return }
        let req: String
        if !coversH {
            // Black above/below: ask for a shorter desktop.
            // Cap the width at the current one so a wider, shorter mode can't win on area.
            req = "\(cur.w),\(cur.h - 1)"
        } else {
            // Black on the sides: ask for a narrower desktop.
            // Cap the height at the current one so a taller, narrower mode can't win on area.
            req = "\(cur.w - 1),\(cur.h)"
        }
        kbShapeTries += 1
        kbShapePendingRefine = true
        kbShapeWant = req
        if session.send("sz,\(req)") { lastSz = req }
    }

    /// Immediate restore (leaving the session or backgrounding).
    private func restoreKeyboardShapeNow() {
        kbShapeTimer?.invalidate()
        guard kbShapeActive else { return }
        kbShapeActive = false
        kbShapeWant = nil
        if let before = kbShapeBefore { session.send("sz,\(before)") }
        if !kbShapeWasResized { resized.remove(display) }
        kbShapeBefore = nil
    }

    private func scheduleResize() {
        guard resizeScale != nil || vdAvailable || (windowMode.active && windowMode.autoResize) else { return }
        resizeTimer?.invalidate()
        resizeTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in self?.sendResize() }
    }

    private func sendResize() {
        if windowMode.active {
            sendWindowAutoResizeIfNeeded()
            return
        }
        if kbShapeActive {
            if let want = kbShapeWant, want != lastSz, session.send("sz,\(want)") { lastSz = want }
            return
        }
        if vdAvailable && useVirtual {
            sendVirtualDisplay()
            return
        }
        // Mac displays only offer landscape modes; a portrait size makes the host pick a tiny one.
        // ponytail: portrait keeps the current desktop letterboxed; add rotated modes if the host learns them.
        guard let base = resizeScale else { return }
        if ExternalDisplay.isActive {
            if density == 0 {
                if resized.contains(display), let own = ownSize[display], session.send("sz,\(own)") {
                    lastSz = own
                    resized.remove(display)
                }
                return
            }
            guard let win = ExternalDisplay.window, win.bounds.width > 0, win.bounds.height > 0 else { return }
            let native = Double(ExternalDisplay.screenScale)
            let scale = [base, (base + native) / 2, native][min(max(density, 1), 3) - 1]
            let px = InputMap.nativePixels(widthPoints: win.bounds.width, heightPoints: win.bounds.height, scale: scale)
            let key = "\(px.0),\(px.1)"
            guard key != lastSz else { return }
            if session.send("sz,\(key)") {
                lastSz = key
                resized.insert(display)
            }
            return
        }
        if density == 0 {
            // Back to the display's own size, only if we changed it. Done only once sent;
            // while disconnected it is retried after the next hello.
            // ponytail: sets the same-sized mode, not necessarily the user's exact one (refresh rate, HiDPI).
            if resized.contains(display), let own = ownSize[display], session.send("sz,\(own)") {
                lastSz = own
                resized.remove(display)
            }
            return
        }
        guard view.bounds.width >= view.bounds.height else { return }
        // Desktop pixels asked per window point: the host's own scale (Mac points as big as
        // iPad points) up to this screen's pixel density (one desktop pixel per device pixel).
        let native = Double(nativeScale)
        let scale = [base, (base + native) / 2, native][min(max(density, 1), 3) - 1]
        let w = Int((view.bounds.width * scale).rounded()), h = Int((view.bounds.height * scale).rounded())
        let key = "\(w),\(h)"
        guard key != lastSz else { return }
        // Counted only once sent; while disconnected it is retried after the next hello.
        if session.send("sz,\(key)") {
            lastSz = key
            resized.insert(display)
        }
    }

    private func placeCursor() {
        cursorLayer.position = CGPoint(x: cursor.x - hotspot.x, y: cursor.y - hotspot.y)
    }

    private func toDesk(_ p: CGPoint) -> CGPoint { desk.convert(p, from: view) }

    /// Moves the remote pointer to a desktop point (clamped) and sends `m` when it changed.
    private func move(to p: CGPoint) {
        guard W > 0 else { return }
        cursor = CGPoint(x: min(max(p.x, 0), W - 1), y: min(max(p.y, 0), H - 1))
        placeCursor()
        let s = "m,\(Int(cursor.x.rounded())),\(Int(cursor.y.rounded()))"
        if s != lastMove { lastMove = s; session.send(s) }
        // Keyboard up in portrait: the desktop is wider than the screen, so pan to keep
        // the pointer (or the last touch point) in view.
        if splitTopMode, !pinching { followCursor() }
    }

    private func button(_ b: Int, _ down: Bool) { session.send("b,\(b),\(down ? 1 : 0)") }
    private func click(_ b: Int = 1) { button(b, true); button(b, false) }

    private func scroll(_ dPt: CGPoint, perPoint: CGFloat? = nil) {
        let k = perPoint ?? phonePerPt
        let d = InputMap.voxlScrollDelta(from: CGPoint(x: dPt.x * k, y: dPt.y * k))
        scrollAcc.x += d.x
        scrollAcc.y += d.y
        guard abs(scrollAcc.x) >= 0.5 || abs(scrollAcc.y) >= 0.5 else { return }
        session.send(String(format: "sp,%.1f,%.1f", scrollAcc.x, scrollAcc.y))
        scrollAcc = .zero
    }

    /// Keeps the cursor in sight when zoomed in (trackpad mode) or above the soft keyboard.
    private func followCursor() {
        guard !ExternalDisplay.isActive, zoom > 1 || covered > 0, W > 0 else { return }
        let p = view.convert(cursor, from: desk), m: CGFloat = 40
        let b = view.bounds, bottom = (splitTopMode ? splitTopBottomY : b.height - covered) - m
        let topLimit = splitTopMode ? view.safeAreaInsets.top + m : m
        if p.x < m { offset.x += m - p.x } else if p.x > b.width - m { offset.x -= p.x - (b.width - m) }
        if p.y < topLimit { offset.y += topLimit - p.y } else if p.y > bottom { offset.y -= p.y - bottom }
        layoutDesk()
    }

    // MARK: gestures (direct touch)

    private func setupGestures() {
        let direct = [NSNumber(value: UITouch.TouchType.direct.rawValue)]

        let tap2 = UITapGestureRecognizer(target: self, action: #selector(tapped2))
        tap2.numberOfTouchesRequired = 2
        let tap1 = UITapGestureRecognizer(target: self, action: #selector(tapped1))
        let long = UILongPressGestureRecognizer(target: self, action: #selector(longPressed))
        long.minimumPressDuration = 0.4
        let pan1 = UIPanGestureRecognizer(target: self, action: #selector(panned1))
        pan1.maximumNumberOfTouches = 1
        let pan2 = UIPanGestureRecognizer(target: self, action: #selector(panned2))
        pan2.minimumNumberOfTouches = 2
        pan2.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        for g in [tap1, tap2, long, pan1, pan2, pinch] as [UIGestureRecognizer] {
            g.allowedTouchTypes = direct
            g.delegate = self
            view.addGestureRecognizer(g)
        }

        // Magic Keyboard trackpad / mouse wheel scrolling.
        let wheel = UIPanGestureRecognizer(target: self, action: #selector(wheeled))
        wheel.allowedScrollTypesMask = .all
        wheel.allowedTouchTypes = []
        view.addGestureRecognizer(wheel)

        view.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered)))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if laptopActive, let v = touch.view, v.isDescendant(of: laptopDeck) { return false }
        return true
    }

    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
        let pair = [a, b]
        return pair.contains { $0 is UIPinchGestureRecognizer } && pair.contains { ($0 as? UIPanGestureRecognizer)?.minimumNumberOfTouches == 2 }
    }

    @objc private func tapped1(_ g: UITapGestureRecognizer) {
        if !trackpad, !ExternalDisplay.isActive { move(to: toDesk(g.location(in: view))) }
        click()
    }

    @objc private func tapped2(_ g: UITapGestureRecognizer) {
        if !trackpad, !ExternalDisplay.isActive { move(to: toDesk(g.location(in: view))) }
        click(3)
    }

    @objc private func longPressed(_ g: UILongPressGestureRecognizer) {
        if trackpad || ExternalDisplay.isActive {
            // Hold, then drag: left-button drag from the cursor.
            switch g.state {
            case .began: lastLong = g.location(in: view); button(1, true)
            case .changed:
                let p = g.location(in: view)
                relative(CGPoint(x: p.x - lastLong.x, y: p.y - lastLong.y))
                lastLong = p
            case .ended, .cancelled, .failed: button(1, false)
            default: break
            }
        } else if g.state == .began {
            move(to: toDesk(g.location(in: view)))
            click(3)
        }
    }
    private var lastLong = CGPoint.zero

    private func relative(_ d: CGPoint, forMouse: Bool = false) {
        let k: CGFloat = forMouse ? 1 : trackpadGain * phonePerPt
        move(to: CGPoint(x: cursor.x + d.x * k, y: cursor.y + d.y * k))
        followCursor()
    }

    @objc private func panned1(_ g: UIPanGestureRecognizer) {
        if trackpad || ExternalDisplay.isActive {
            relative(g.translation(in: view))
            g.setTranslation(.zero, in: view)
            return
        }
        switch g.state {
        case .began:
            let t = g.translation(in: view), p = g.location(in: view)
            move(to: toDesk(CGPoint(x: p.x - t.x, y: p.y - t.y)))
            button(1, true)
            move(to: toDesk(p))
        case .changed: move(to: toDesk(g.location(in: view)))
        case .ended, .cancelled, .failed: button(1, false)
        default: break
        }
    }

    @objc private func panned2(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: view)
        g.setTranslation(.zero, in: view)
        if (pinching || keyboardPortrait || (laptopActive && zoom > 1)), !ExternalDisplay.isActive {
            offset.x += t.x; offset.y += t.y
            layoutDesk()
        } else if g.state == .changed {
            scroll(t)
        }
        if g.state == .ended || g.state == .cancelled { scrollAcc = .zero }
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        if ExternalDisplay.isActive { return }
        switch g.state {
        case .began: pinching = false
        case .changed:
            if !pinching {
                guard abs(g.scale - 1) > 0.15 else { return }
                pinching = true
            }
            let c = g.location(in: view), anchor = toDesk(c)
            zoom = min(max(zoom * g.scale, minZoom), 5)
            g.scale = 1
            let s = fit * zoom
            offset = CGPoint(x: c.x - (anchor.x - W / 2) * s - view.bounds.midX,
                             y: c.y - (anchor.y - H / 2) * s - view.bounds.midY)
            layoutDesk()
        default:
            if pinching, zoom < 1.05 {
                zoom = 1; offset.x = 0
                if covered == 0 { offset.y = 0 }
                layoutDesk()
            }
            pinching = false
        }
    }

    // MARK: pointer (Magic Keyboard trackpad / mouse)

    func pointerInteraction(_ i: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? { .hidden() }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        // On a monitor the pointer is relative (GCMouse / lock); don't jump to a phone coordinate.
        guard !ExternalDisplay.isActive else { return }
        move(to: toDesk(g.location(in: view)))
    }

    @objc private func wheeled(_ g: UIPanGestureRecognizer) {
        if !ExternalDisplay.isActive { move(to: toDesk(g.location(in: view))) }
        scroll(g.translation(in: view), perPoint: ExternalDisplay.isActive ? 1 : deskPerPt)
        g.setTranslation(.zero, in: view)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches where t.type == .indirectPointer {
            let mask = event?.buttonMask ?? .primary
            let b = InputMap.pointerButton(primary: mask.contains(.primary),
                                           secondary: mask.contains(.secondary),
                                           middle: mask.contains(.button(3)))
            pointerButtons[ObjectIdentifier(t)] = b
            if !ExternalDisplay.isActive { move(to: toDesk(t.location(in: view))) }
            button(b, true)
        }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !ExternalDisplay.isActive {
            for t in touches where t.type == .indirectPointer { move(to: toDesk(t.location(in: view))) }
        }
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        pointerUp(touches)
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        pointerUp(touches)
        super.touchesCancelled(touches, with: event)
    }

    private func pointerUp(_ touches: Set<UITouch>) {
        for t in touches where t.type == .indirectPointer {
            if let b = pointerButtons.removeValue(forKey: ObjectIdentifier(t)) {
                if !ExternalDisplay.isActive { move(to: toDesk(t.location(in: view))) }
                button(b, false)
            }
        }
    }

    private func setupMouse() {
        let nc = NotificationCenter.default
        mouseObservers = [
            nc.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] n in
                self?.attachMouse(n.object as? GCMouse)
            },
            nc.addObserver(forName: .GCMouseDidDisconnect, object: nil, queue: .main) { [weak self] n in
                (n.object as? GCMouse)?.mouseInput?.mouseMovedHandler = nil
                self?.setNeedsUpdateOfPrefersPointerLocked()
            },
        ]
        GCMouse.mice().forEach { attachMouse($0) }
    }

    private func attachMouse(_ mouse: GCMouse?) {
        guard let input = mouse?.mouseInput else { return }
        input.mouseMovedHandler = { [weak self] _, dx, dy in
            guard let self, ExternalDisplay.isActive else { return }
            self.relative(CGPoint(x: CGFloat(dx), y: CGFloat(dy)), forMouse: true)
        }
        setNeedsUpdateOfPrefersPointerLocked()
    }

    // MARK: keyboard

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handlePresses(presses, down: true) { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handlePresses(presses, down: false) { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handlePresses(presses, down: false) { super.pressesCancelled(presses, with: event) }
    }

    /// Returns true when every press was a keyboard key sent to the host.
    @discardableResult
    func handlePresses(_ presses: Set<UIPress>, down: Bool) -> Bool {
        var handled = true
        for p in presses {
            guard let k = p.key else { handled = false; continue }
            let code = k.keyCode.rawValue
            if down {
                guard let raw = keysym(k) else { continue }
                let sym = InputMap.remap(raw, cmdAsCtrl: cmdAsCtrl)
                heldKeys[code] = sym
                key(sym, true)
                if !InputMap.isModifier(sym) { startRepeat(sym) }
            } else if let sym = heldKeys.removeValue(forKey: code) {
                if repeatingSym == sym { stopRepeat() }
                key(sym, false)
            }
        }
        return handled
    }

    func key(_ sym: Int, _ down: Bool) {
        // Something copied in an app beside Voxl (Split View) sends no notification:
        // sync before a V reaches the host, so Cmd+V there pastes it.
        if down, sym == 0x76 || sym == 0x56 { session.sendPasteboard() }
        session.send("k,\(sym),\(down ? 1 : 0)")
    }

    /// Taps a key with the soft-keyboard sticky modifiers held, then clears them.
    /// Sends Cmd+`sym` as one shortcut. If Cmd is already held on a hardware keyboard
    /// (and so already down on the host), only the key is sent.
    func cmdCombo(_ sym: Int) {
        if heldKeys.values.contains(sym) { return } // already delivered via pressesBegan
        let cmd = InputMap.remap(0xffeb, cmdAsCtrl: cmdAsCtrl)
        let held = heldKeys.values.contains(cmd)
        if !held { key(cmd, true) }
        key(sym, true); key(sym, false)
        if !held { key(cmd, false) }
    }

    /// iPadOS keeps these for itself (Spotlight, app switcher, Hide, Quit, …). Asking
    /// for priority gets some of them to the app; the key bar's buttons work either way.
    static let systemShortcuts: [UIKeyCommand] = InputMap.systemShortcutInputs.map { input, sym in
        let c = UIKeyCommand(title: "", action: #selector(RemoteViewController.systemShortcut(_:)),
                             input: input, modifierFlags: .command, propertyList: sym)
        c.wantsPriorityOverSystemBehavior = true
        return c
    }

    override var keyCommands: [UIKeyCommand]? { RemoteViewController.systemShortcuts }

    @objc func systemShortcut(_ c: UIKeyCommand) {
        if let sym = c.propertyList as? Int { cmdCombo(sym) }
    }

    func tap(_ sym: Int) {
        let mods = keyInput.takeModifiers().map { InputMap.remap($0, cmdAsCtrl: cmdAsCtrl) }
        mods.forEach { key($0, true) }
        key(sym, true); key(sym, false)
        mods.reversed().forEach { key($0, false) }
    }

    private func startRepeat(_ sym: Int) {
        stopRepeat()
        repeatingSym = sym
        let first = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
            self?.fireRepeat()
            let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.fireRepeat() }
            t.tolerance = 0.01
            RunLoop.main.add(t, forMode: .common)
            self?.repeatTimer = t
        }
        RunLoop.main.add(first, forMode: .common)
        repeatTimer = first
    }

    private func fireRepeat() {
        guard let sym = repeatingSym else { return stopRepeat() }
        key(sym, true)
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        repeatingSym = nil
    }

    private func releaseAll() {
        stopRepeat()
        session.send("r")
        heldKeys.removeAll()
        pointerButtons.removeAll()
    }

    private func keysym(_ k: UIKey) -> Int? {
        InputMap.keysym(hid: UInt32(k.keyCode.rawValue),
                        characters: k.characters,
                        charactersIgnoringModifiers: k.charactersIgnoringModifiers,
                        commandControlAlt: !k.modifierFlags.intersection([.command, .control, .alternate]).isEmpty)
    }

    static func keysym(for u: Unicode.Scalar) -> Int { InputMap.keysym(for: u) }
}

/// Hidden first responder that brings up the soft keyboard and its key toolbar.
final class KeyInput: UIView, UIKeyInput {
    weak var owner: RemoteViewController?
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

    private var modItems: [(UIBarButtonItem, Int)] = []
    private lazy var toolbar: UIToolbar = {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 100, height: 44))
        func item(_ title: String, _ tag: Int, symbol: String? = nil) -> UIBarButtonItem {
            let i = symbol.map { UIBarButtonItem(image: UIImage(systemName: $0), style: .plain, target: self, action: #selector(tapped)) }
                ?? UIBarButtonItem(title: title, style: .plain, target: self, action: #selector(tapped))
            i.tag = tag
            return i
        }
        let mods = [item("Shift", 0xffe1), item("Cmd", 0xffeb), item("Ctrl", 0xffe3), item("Opt", 0xffe9)]
        modItems = mods.map { ($0, $0.tag) }
        let hide = UIBarButtonItem(image: UIImage(systemName: "keyboard.chevron.compact.down"), style: .plain, target: self, action: #selector(hide))
        // Shortcuts iPadOS takes for itself when typed, sent as one combo.
        func combo(_ title: String, _ sym: Int) -> UIBarButtonItem {
            UIBarButtonItem(title: title, primaryAction: UIAction { [weak self] _ in self?.owner?.cmdCombo(sym) })
        }
        bar.items = [item("Esc", 0xff1b), item("Tab", 0xff09)] + mods + [
            combo("⌘Space", 0x20), combo("⌘Tab", 0xff09),
            .flexibleSpace(),
            item("", 0xff51, symbol: "arrow.left"), item("", 0xff52, symbol: "arrow.up"),
            item("", 0xff54, symbol: "arrow.down"), item("", 0xff53, symbol: "arrow.right"),
            .flexibleSpace(), hide,
        ]
        return bar
    }()

    override var canBecomeFirstResponder: Bool { true }
    private lazy var keyBar = KeyBarScroll(toolbar)
    override var inputAccessoryView: UIView? { keyBar }
    override var keyCommands: [UIKeyCommand]? { RemoteViewController.systemShortcuts }
    @objc func systemShortcut(_ c: UIKeyCommand) { owner?.systemShortcut(c) }
    var hasText: Bool { true }

    func insertText(_ text: String) {
        for u in text.unicodeScalars {
            owner?.tap(u == "\n" ? 0xff0d : RemoteViewController.keysym(for: u))
        }
    }

    func deleteBackward() { owner?.tap(0xff08) }

    /// Sticky modifiers currently on; turns them off (one-shot, like Jump).
    func takeModifiers() -> [Int] {
        let on = modItems.filter { $0.0.isSelected }.map(\.1)
        modItems.forEach { $0.0.isSelected = false }
        return on
    }

    @objc private func tapped(_ i: UIBarButtonItem) {
        if modItems.contains(where: { $0.0 === i }) { i.isSelected.toggle() } else { owner?.tap(i.tag) }
    }

    @objc private func hide() {
        resignFirstResponder()
        owner?.becomeFirstResponder()
    }

    // Hardware keys while the soft keyboard is up go straight to the host, not insertText.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) { owner?.handlePresses(presses, down: true) }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) { owner?.handlePresses(presses, down: false) }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { owner?.handlePresses(presses, down: false) }
}

/// The key bar, scrolled sideways when the screen is narrower than its buttons (iPhone).
final class KeyBarScroll: UIScrollView {
    private let bar: UIToolbar
    private static let minWidth: CGFloat = 1100 // every button shown, no "…" overflow

    init(_ bar: UIToolbar) {
        self.bar = bar
        super.init(frame: CGRect(x: 0, y: 0, width: 100, height: 44))
        autoresizingMask = .flexibleWidth
        showsHorizontalScrollIndicator = false
        addSubview(bar)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        bar.frame = CGRect(x: 0, y: 0, width: max(bounds.width, KeyBarScroll.minWidth), height: bounds.height)
        contentSize = bar.frame.size
    }
}

extension RemoteViewController: DuoRemoteControlling {
    var duoHost: Host { session.host }
    func duoToggleKeyboard() { toggleKeyboard() }
    /// Toolbar buttons the sidebar offers as rows (Keyboard has its own row).
    func duoChromeButtons() -> [UIButton] {
        sidebarButtons.filter { $0.1 != "Keyboard" }.map { b, name in
            if b.accessibilityLabel == nil || b.accessibilityLabel == "" { b.accessibilityLabel = name }
            if name == "Audio" || name == "Input mode" { b.accessibilityLabel = name }
            return b
        }
    }

    func duoObserveLayout() {
        NotificationCenter.default.addObserver(forName: DuoLayout.changed, object: nil, queue: .main) { [weak self] _ in
            self?.applyDuoChrome()
            self?.zoom = 1; self?.offset = .zero
            self?.view.setNeedsLayout()
            self?.layoutDesk()
        }
    }
}


extension RemoteViewController {
    /// Persists and applies the laptop bottom-half layout (keyboard deck vs trackpad + shortcut bar).
    func setLaptopDeckLayout(_ layout: LaptopDeckLayout) {
        LaptopDeckLayout.save(layout)
        laptopDeck.setDeckLayout(layout)
        laptopDeck.resetState()
        updateLaptopMenu()
        view.setNeedsLayout()
    }

    func laptopDeckDidRequestLayout(_ layout: LaptopDeckLayout) {
        setLaptopDeckLayout(layout)
    }

    func laptopDeckDidToggleInputMode() {
        setInputMode(inputMode.toggled)
    }

    func laptopDeckKeyTap(modifiers: [Int], keysym: Int) {
        modifiers.forEach { key($0, true) }
        key(keysym, true); key(keysym, false)
        modifiers.reversed().forEach { key($0, false) }
    }

    func laptopDeckTrackpadMove(_ delta: CGPoint) {
        relative(delta)
    }

    func laptopDeckTrackpadClick(button: Int) {
        click(button)
    }

    func laptopDeckTrackpadButton(_ button: Int, down: Bool) {
        self.button(button, down)
    }

    func laptopDeckTrackpadScroll(_ delta: CGPoint) {
        scroll(delta)
    }

    func laptopDeckTrackpadScrollEnd() {
        scrollAcc = .zero
    }
}
