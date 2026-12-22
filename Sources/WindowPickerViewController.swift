import UIKit

protocol WindowPickerDelegate: AnyObject {
    func windowPickerDidRequestRefresh()
    func windowPickerDidSelectFollow()
    func windowPickerDidSelectWindow(_ id: Int)
    func windowPickerDidSelectFullDesktop()
    func windowPickerDidToggleAutoResize(_ on: Bool)
}

/// Sheet for picking a single macOS app window, following the active window,
/// toggling AX auto-resize, or returning to the full desktop.
final class WindowPickerViewController: UITableViewController {
    weak var delegate: WindowPickerDelegate?
    private var state: WindowModeState
    private var windows: [RemoteWindow]

    init(state: WindowModeState, windows: [RemoteWindow]) {
        self.state = state
        self.windows = windows
        super.init(style: .insetGrouped)
        title = "Window Mode"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .refresh,
            target: self,
            action: #selector(refreshTapped)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(doneTapped)
        )
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    }

    func update(state: WindowModeState, windows: [RemoteWindow]) {
        self.state = state
        self.windows = windows
        if isViewLoaded { tableView.reloadData() }
    }

    @objc private func refreshTapped() {
        delegate?.windowPickerDidRequestRefresh()
    }

    @objc private func doneTapped() {
        dismiss(animated: true)
    }

    @objc private func autoResizeChanged(_ sender: UISwitch) {
        state.autoResize = sender.isOn
        delegate?.windowPickerDidToggleAutoResize(sender.isOn)
    }

    // MARK: UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "Mode" : "Open Windows"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 && !state.axTrusted {
            return "Accessibility permission is off on the Mac; auto-raise and auto-resize require Accessibility."
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return 3 }
        return max(windows.count, 1)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        if indexPath.section == 0 {
            switch indexPath.row {
            case 0:
                cell.textLabel?.text = "Full desktop"
                cell.imageView?.image = UIImage(systemName: "macwindow.on.rectangle")
                cell.accessoryType = !state.active ? .checkmark : .none
            case 1:
                cell.textLabel?.text = "Follow active window"
                cell.detailTextLabel?.text = state.follow && !state.app.isEmpty ? "\(state.app) — \(state.title)" : "Tracks the frontmost Mac window"
                cell.imageView?.image = UIImage(systemName: "macwindow")
                cell.accessoryType = (state.active && state.follow) ? .checkmark : .none
            default:
                cell.textLabel?.text = "Auto-resize window to fit screen"
                cell.detailTextLabel?.text = "Restores original Mac frame on exit"
                cell.selectionStyle = .none
                let sw = UISwitch()
                sw.isOn = state.autoResize
                sw.isEnabled = state.axTrusted
                sw.addTarget(self, action: #selector(autoResizeChanged(_:)), for: .valueChanged)
                cell.accessoryView = sw
            }
            return cell
        }

        if windows.isEmpty {
            cell.textLabel?.text = "No open windows found"
            cell.textLabel?.textColor = .secondaryLabel
            cell.selectionStyle = .none
            return cell
        }

        let w = windows[indexPath.row]
        cell.textLabel?.text = w.app.isEmpty ? w.title : w.app
        cell.detailTextLabel?.text = w.app.isEmpty ? nil : w.title
        cell.detailTextLabel?.textColor = .secondaryLabel
        let pinned = state.active && !state.follow && state.windowId == w.id
        cell.accessoryType = pinned ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            switch indexPath.row {
            case 0:
                delegate?.windowPickerDidSelectFullDesktop()
                dismiss(animated: true)
            case 1:
                delegate?.windowPickerDidSelectFollow()
                dismiss(animated: true)
            default:
                break
            }
            return
        }
        guard indexPath.row < windows.count else { return }
        delegate?.windowPickerDidSelectWindow(windows[indexPath.row].id)
        dismiss(animated: true)
    }
}
