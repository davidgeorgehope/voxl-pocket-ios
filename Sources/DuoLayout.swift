import UIKit

/// Layout for the foldable iPhone Duo (and iPads): on a wide window the saved hosts and
/// the session controls sit in a sidebar beside the desktop; anywhere, the desktop can
/// fill its whole area edge to edge. Folded (phone-width) windows keep the old layout.
enum DuoLayout {
    static let changed = Notification.Name("VoxlDuoLayoutChanged")
    static let sidebarWidth: CGFloat = 250

    /// Wide = both sides at least 600 pt: the unfolded Duo (669x951) and iPads, but not a
    /// folded Duo cover screen (466x678) or any phone, portrait or landscape.
    static func isWide(_ size: CGSize) -> Bool { min(size.width, size.height) >= 600 }

    private static func flag(_ key: String, default def: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? def
    }

    /// Full screen: no sidebar, desktop scaled to fill (cropping the overflow, which can be panned).
    static var fullScreen: Bool {
        get { flag("duoFullScreen", default: false) }
        set { UserDefaults.standard.set(newValue, forKey: "duoFullScreen"); post() }
    }

    /// Sidebar shown on wide windows (split layout). On by default.
    static var sidebarShown: Bool {
        get { flag("duoSidebar", default: true) }
        set { UserDefaults.standard.set(newValue, forKey: "duoSidebar"); post() }
    }

    private static func post() { NotificationCenter.default.post(name: changed, object: nil) }

    /// The desktop fills its area in full screen, and in the split layout (sidebar showing).
    static func fillsArea(windowSize: CGSize?) -> Bool {
        if LaptopMode.isSessionActive { return false }
        if fullScreen { return true }
        guard let s = windowSize else { return false }
        return isWide(s) && sidebarShown
    }

    /// Whole-window size, so a remote view narrowed by the sidebar still knows the window is wide.
    static func windowSize(of view: UIView) -> CGSize? { view.window?.bounds.size }
}

/// A remote desktop screen the sidebar can drive.
protocol DuoRemoteControlling: AnyObject {
    var duoHost: Host { get }
    func duoToggleKeyboard()
    func duoChromeButtons() -> [UIButton]
}

/// Sidebar for wide windows: hosts on top, controls for the open session below.
final class DuoSidebarViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    weak var shell: DuoShellViewController?
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let controls = UIStackView()
    private var hosts = Hosts.all

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        let title = UILabel()
        title.text = "Voxl Pocket"
        title.font = .preferredFont(forTextStyle: .headline)
        let add = UIButton(type: .system)
        add.setImage(UIImage(systemName: "plus"), for: .normal)
        add.accessibilityLabel = "Add Host"
        add.addAction(UIAction { [weak self] _ in self?.shell?.picker.addHost() }, for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [title, UIView(), add])
        header.alignment = .center

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.register(UITableViewCell.self, forCellReuseIdentifier: "host")
        let rc = UIRefreshControl()
        rc.addTarget(self, action: #selector(pullRefresh), for: .valueChanged)
        table.refreshControl = rc
        NotificationCenter.default.addObserver(forName: NearbyDiscovery.changed, object: nil, queue: .main) { [weak self] _ in
            self?.table.refreshControl?.endRefreshing()
            self?.reload()
        }

        controls.axis = .vertical
        controls.spacing = 4
        controls.alignment = .fill

        let stack = UIStackView(arrangedSubviews: [header, table, controls])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
        ])
    }

    @objc private func pullRefresh() { NearbyDiscovery.shared.scan() }

    private var nearby: [NearbyServer] {
        NearbyDiscovery.shared.servers.filter { n in !hosts.contains(where: { $0.url == n.url }) }
    }
    private func isNearby(_ s: Int) -> Bool { !nearby.isEmpty && s == 0 }

    func reload() {
        hosts = Hosts.all
        table.reloadData()
        rebuildControls()
    }

    private var remote: DuoRemoteControlling? {
        shell?.nav.topViewController as? DuoRemoteControlling
    }

    private func row(_ title: String, _ symbol: String, menu: UIMenu? = nil, _ action: @escaping () -> Void) -> UIButton {
        var c = UIButton.Configuration.plain()
        c.title = title
        c.image = UIImage(systemName: symbol)
        c.imagePadding = 10
        c.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 6)
        let b = UIButton(configuration: c)
        b.contentHorizontalAlignment = .leading
        b.tintColor = .label
        if let menu { b.menu = menu; b.showsMenuAsPrimaryAction = true }
        else { b.addAction(UIAction { _ in action() }, for: .touchUpInside) }
        return b
    }

    private func rebuildControls() {
        controls.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let r = remote {
            controls.addArrangedSubview(row("Keyboard", "keyboard") { [weak r] in r?.duoToggleKeyboard() })
            controls.addArrangedSubview(row("Host settings", "gearshape") { [weak self] in self?.shell?.showSettings(r.duoHost) })
            // The session's own toolbar buttons (display, text size, shortcuts, audio, scrolling, mode)
            // as sidebar rows, so they stay reachable.
            for b in r.duoChromeButtons() where !b.isHidden {
                let name = b.accessibilityLabel ?? "Option"
                if let m = b.menu, b.showsMenuAsPrimaryAction {
                    controls.addArrangedSubview(row(name, "ellipsis.circle", menu: m) {})
                } else {
                    controls.addArrangedSubview(row(name, "circle.grid.2x2") { [weak b] in
                        b?.sendActions(for: .touchUpInside)
                    })
                }
            }
            controls.addArrangedSubview(row("Disconnect", "xmark.circle") { [weak self] in self?.shell?.disconnect() })
        }
        controls.addArrangedSubview(row("Full Screen", "arrow.up.left.and.arrow.down.right") { DuoLayout.fullScreen = true })
        controls.addArrangedSubview(row("Hide Sidebar", "sidebar.left") { DuoLayout.sidebarShown = false })
    }

    func numberOfSections(in t: UITableView) -> Int { nearby.isEmpty ? 1 : 2 }
    func tableView(_ t: UITableView, numberOfRowsInSection s: Int) -> Int { isNearby(s) ? nearby.count : hosts.count }
    func tableView(_ t: UITableView, titleForHeaderInSection s: Int) -> String? { isNearby(s) ? "Nearby" : "Computers" }

    func tableView(_ t: UITableView, cellForRowAt i: IndexPath) -> UITableViewCell {
        let cell = t.dequeueReusableCell(withIdentifier: "host", for: i)
        if isNearby(i.section) {
            let n = nearby[i.row]
            var c = UIListContentConfiguration.subtitleCell()
            c.text = n.ip
            c.textProperties.numberOfLines = 1
            c.secondaryText = n.label ?? "voxl · port 6901"
            c.secondaryTextProperties.color = .secondaryLabel
            c.image = UIImage(systemName: "wifi")
            c.imageProperties.tintColor = .systemGreen
            cell.contentConfiguration = c
            cell.backgroundColor = .tertiarySystemBackground
            cell.accessoryType = .none
            return cell
        }
        let h = hosts[i.row]
        var c = UIListContentConfiguration.subtitleCell()
        c.text = h.name
        c.textProperties.numberOfLines = 2
        c.secondaryText = h.usesHP ? "High Performance" : (URLComponents(string: h.url)?.port).map { "Port \($0)" }
        c.secondaryTextProperties.color = .secondaryLabel
        c.image = UIImage(systemName: h.usesHP ? "bolt.horizontal.circle.fill" : "desktopcomputer")
        cell.contentConfiguration = c
        cell.backgroundColor = .tertiarySystemBackground
        let open = (shell?.nav.topViewController as? DuoRemoteControlling)?.duoHost.url == h.url
        cell.accessoryType = open ? .checkmark : .none
        return cell
    }

    func tableView(_ t: UITableView, didSelectRowAt i: IndexPath) {
        t.deselectRow(at: i, animated: true)
        if isNearby(i.section) { shell?.picker.addNearby(nearby[i.row]); return }
        shell?.picker.open(hosts[i.row])
    }

    func tableView(_ t: UITableView, trailingSwipeActionsConfigurationForRowAt i: IndexPath) -> UISwipeActionsConfiguration? {
        guard !isNearby(i.section) else { return nil }
        let h = hosts[i.row]
        return UISwipeActionsConfiguration(actions: [UIContextualAction(style: .normal, title: "Settings") { [weak self] _, _, done in
            self?.shell?.showSettings(h); done(true)
        }])
    }
}

/// Root container: the existing navigation stack, plus the sidebar on wide windows.
final class DuoShellViewController: UIViewController {
    let nav: UINavigationController
    let picker: HostPickerViewController
    private let sidebar = DuoSidebarViewController()
    private var navLeading: NSLayoutConstraint!
    private let overlay = UIStackView()
    private var observers: [NSObjectProtocol] = []

    init(picker: HostPickerViewController) {
        self.picker = picker
        nav = UINavigationController(rootViewController: picker)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var childForStatusBarHidden: UIViewController? { nav }
    override var childForHomeIndicatorAutoHidden: UIViewController? { nav }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        sidebar.shell = self
        addChild(sidebar)
        sidebar.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(sidebar.view)
        sidebar.didMove(toParent: self)

        addChild(nav)
        nav.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(nav.view)
        nav.didMove(toParent: self)
        navLeading = nav.view.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        NSLayoutConstraint.activate([
            sidebar.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sidebar.view.topAnchor.constraint(equalTo: view.topAnchor),
            sidebar.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            sidebar.view.widthAnchor.constraint(equalToConstant: DuoLayout.sidebarWidth),
            navLeading,
            nav.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            nav.view.topAnchor.constraint(equalTo: view.topAnchor),
            nav.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // Small floating controls when the sidebar is not showing on a wide window.
        overlay.axis = .vertical
        overlay.spacing = 8
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            overlay.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: DuoLayout.changed, object: nil, queue: .main) { [weak self] _ in
            self?.applyLayout()
        })
        observers.append(nc.addObserver(forName: LaptopMode.changed, object: nil, queue: .main) { [weak self] _ in
            self?.applyLayout()
        })
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyLayout()
    }

    private var lastState = ""

    /// Split on wide windows unless full screen or the sidebar was hidden; phone layout otherwise.
    func applyLayout() {
        let wide = DuoLayout.isWide(view.bounds.size)
        let laptop = LaptopMode.isSessionActive
        let split = wide && DuoLayout.sidebarShown && !DuoLayout.fullScreen && !laptop
        sidebar.view.isHidden = !split
        let lead = split ? DuoLayout.sidebarWidth : 0
        if navLeading.constant != lead { navLeading.constant = lead }
        let state = "\(wide) \(split) \(laptop) \(DuoLayout.fullScreen) \(DuoLayout.sidebarShown) \(nav.viewControllers.count) \(String(describing: type(of: nav.topViewController!)))"
        guard state != lastState else { return }
        lastState = state
        if split { sidebar.reload() }
        rebuildOverlay(wide: wide, split: split)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: DuoLayout.changed, object: self)
        }
    }

    private func overlayButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: symbol), for: .normal)
        b.accessibilityLabel = label
        b.tintColor = .white
        b.backgroundColor = UIColor(white: 0, alpha: 0.45)
        b.layer.cornerRadius = 20
        b.widthAnchor.constraint(equalToConstant: 40).isActive = true
        b.heightAnchor.constraint(equalToConstant: 40).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    private func rebuildOverlay(wide: Bool, split: Bool) {
        overlay.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if LaptopMode.isSessionActive {
            overlay.isHidden = true
            return
        }
        let inSession = nav.topViewController is DuoRemoteControlling
        if DuoLayout.fullScreen {
            overlay.addArrangedSubview(overlayButton("arrow.down.right.and.arrow.up.left", "Exit Full Screen") {
                DuoLayout.fullScreen = false
            })
        }
        if wide && !split && !DuoLayout.fullScreen {
            overlay.addArrangedSubview(overlayButton("sidebar.left", "Show Sidebar") { DuoLayout.sidebarShown = true })
        }
        if !split && inSession && !DuoLayout.fullScreen {
            overlay.addArrangedSubview(overlayButton("arrow.up.left.and.arrow.down.right", "Full Screen") {
                DuoLayout.fullScreen = true
            })
        }
        overlay.isHidden = overlay.arrangedSubviews.isEmpty
    }

    func showSettings(_ host: Host) {
        nav.pushViewController(HostSettingsViewController(host: host), animated: true)
    }

    func disconnect() {
        nav.popToRootViewController(animated: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        lastState = ""
        applyLayout()
    }
}
