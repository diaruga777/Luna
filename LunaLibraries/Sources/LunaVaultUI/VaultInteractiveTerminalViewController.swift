import SwiftTerm
import UIKit
import LunaVaultBEP

final class VaultInteractiveTerminalViewController: UIViewController, TerminalViewDelegate {
    private struct Ticket: Codable {
        let connection: VaultMacCommandClient.Connection
        let id: UUID
    }

    private let client: VaultMacCommandClient
    private let controller = UUID()
    private let terminal = TerminalView(frame: .zero)
    private let status = UILabel()
    private var ticket: Ticket?
    private var poll: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    private var resizeTask: Task<Void, Never>?
    private var pendingInput = Data()
    private var offset: Int64 = 0
    private var size = (cols: 80, rows: 24)
    private var sentSize: (cols: Int, rows: Int)?
    private var attached = false
    private var waitingHint: String?
    private var openedTicket = false
    private static let ticketKey = "LunaVault.TerminalTicket.v1"

    init(client: VaultMacCommandClient) {
        self.client = client
        super.init(nibName: nil, bundle: nil)
        title = "Terminal"
        navigationItem.largeTitleDisplayMode = .never
        if !client.isDemo, let bytes = UserDefaults.standard.data(forKey: Self.ticketKey) {
            ticket = try? JSONDecoder().decode(Ticket.self, from: bytes)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.font = .preferredFont(forTextStyle: .footnote)
        status.adjustsFontForContentSizeCategory = true
        status.textColor = .secondaryLabel
        status.numberOfLines = 0
        status.text = "Connecting…"
        terminal.terminalDelegate = self
        terminal.linkReporting = .none
        terminal.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        terminal.nativeForegroundColor = UIColor(white: 0.92, alpha: 1)
        terminal.nativeBackgroundColor = UIColor(white: 0.08, alpha: 1)
        terminal.accessibilityLabel = "Terminal"
        let stack = UIStackView(arrangedSubviews: [status, terminal])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
        installTerminalControls()
        NotificationCenter.default.addObserver(self, selector: #selector(background), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(foreground), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    private func installTerminalControls() {
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: [
                UIAction(title: "Take Control", image: UIImage(systemName: "keyboard")) { [weak self] _ in self?.connect(start: false) },
                UIAction(title: "New Terminal", image: UIImage(systemName: "plus")) { [weak self] _ in self?.end(startAnother: true) },
                UIAction(title: "Close Terminal", image: UIImage(systemName: "xmark"), attributes: .destructive) { [weak self] _ in self?.end(startAnother: false) },
            ])),
            UIBarButtonItem(image: UIImage(systemName: "keyboard"), primaryAction: UIAction(title: "Keyboard") { [weak self] _ in
                guard let self else { return }
                if terminal.isFirstResponder { _ = terminal.resignFirstResponder() }
                else { _ = terminal.becomeFirstResponder() }
            }),
        ]
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        connect(start: ticket == nil && !openedTicket)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        background()
    }

    @objc private func foreground() {
        if viewIfLoaded?.window != nil, navigationController?.topViewController === self {
            connect(start: ticket == nil && !openedTicket)
        }
    }

    @objc private func background() {
        poll?.cancel(); poll = nil
        sending?.cancel(); sending = nil
        resizeTask?.cancel(); resizeTask = nil
        pendingInput.removeAll()
        attached = false
    }

    private func save(_ value: Ticket?) {
        let previous = ticket
        ticket = value
        guard !client.isDemo, (value ?? previous)?.connection.isLocal != true else { return }
        UserDefaults.standard.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.ticketKey)
    }

    private func connect(start: Bool) {
        background()
        poll = Task { [weak self, client] in
            do {
                let connection = try await client.connection()
                guard let self, !Task.isCancelled else { return }
                var currentTicket = ticket
                let switched = currentTicket.map {
                    $0.connection != connection && ($0.connection.isLocal || connection.isLocal)
                } ?? false
                if start || switched {
                    if switched {
                        offset = 0
                        terminal.feed(byteArray: [27, 99][...])
                    }
                    let new = Ticket(connection: connection, id: UUID())
                    save(new); openedTicket = true
                    currentTicket = new
                    _ = try await client.control(.terminalStart(id: new.id, cols: size.cols, rows: size.rows), on: connection)
                }
                guard let currentTicket, currentTicket.connection == connection else {
                    setStatus("Terminal ended. Open a new terminal from the menu.")
                    return
                }
                let id = currentTicket.id
                var remote = try await client.control(.terminalAttach(id: id, controller: controller), on: connection).terminal
                sentSize = nil
                var idlePolls = 0
                while !Task.isCancelled {
                    let block = try await client.bytes(.terminalRead(id: id, offset: offset), on: connection)
                    guard !Task.isCancelled else { return }
                    if !block.isEmpty {
                        updateWaitingHint(nil)
                        terminal.feed(byteArray: Array(block)[...])
                        offset += Int64(block.count)
                        continue
                    }
                    if idlePolls % 8 == 0 {
                        remote = try await client.control(.terminalStatus(id), on: connection).terminal
                        guard !Task.isCancelled else { return }
                        updateWaitingHint(remote?.message)
                    }
                    if remote?.ended != false {
                        attached = false
                        _ = terminal.resignFirstResponder()
                        setStatus("Terminal ended. Open a new terminal from the menu.")
                        return
                    }
                    if !attached {
                        attached = true
                        setStatus(remote?.message)
                        waitingHint = remote?.message
                        sendSize()
                    }
                    idlePolls += 1
                    try await Task.sleep(for: .milliseconds(120))
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                attached = false
                setStatus(error.localizedDescription)
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, ticket != nil else { return }
                connect(start: false)
            }
        }
    }

    private func end(startAnother: Bool) {
        let old = ticket
        background()
        Task {
            do {
                if let old {
                    if old.connection.isLocal {
                        _ = try await client.control(.terminalClose(old.id), on: old.connection)
                    } else if try await client.connection() == old.connection {
                        _ = try await client.control(.terminalClose(old.id), on: old.connection)
                    }
                }
                save(nil); openedTicket = !startAnother
                offset = 0
                terminal.feed(byteArray: [27, 99][...])
                if startAnother { connect(start: true) }
                else {
                    _ = terminal.resignFirstResponder()
                    setStatus("Terminal closed.")
                }
            } catch { showVaultCommandError(error, title: "Terminal") }
        }
    }

    private func updateWaitingHint(_ hint: String?) {
        guard attached, status.text == waitingHint, hint != waitingHint else { return }
        setStatus(hint)
        waitingHint = hint
    }

    private func setStatus(_ text: String?) {
        status.text = text
        status.isHidden = text == nil
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        size = (min(512, max(2, newCols)), min(256, max(2, newRows)))
        sendSize()
    }

    private func sendSize() {
        guard attached, let ticket, sentSize?.cols != size.cols || sentSize?.rows != size.rows else { return }
        resizeTask?.cancel()
        let dimensions = size
        resizeTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(75))
                _ = try await client.control(.terminalResize(id: ticket.id, controller: controller,
                    cols: dimensions.cols, rows: dimensions.rows), on: ticket.connection)
                sentSize = dimensions
            } catch {
                if !Task.isCancelled { setStatus(error.localizedDescription) }
            }
        }
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard attached, let ticket else { return }
        guard pendingInput.count + data.count <= 512 * 1024 else {
            setStatus("That paste is too large.")
            return
        }
        pendingInput.append(contentsOf: data)
        guard sending == nil else { return }
        sending = Task {
            defer { sending = nil }
            do {
                while !pendingInput.isEmpty, !Task.isCancelled {
                    let chunk = Data(pendingInput.prefix(1024))
                    pendingInput.removeFirst(chunk.count)
                    // Do not retry a keystroke when its acknowledgement was lost.
                    _ = try await client.control(.terminalWrite(id: ticket.id, controller: controller,
                        encoded: chunk.base64EncodedString()), on: ticket.connection)
                }
            } catch {
                pendingInput.removeAll()
                if !Task.isCancelled { setStatus(error.localizedDescription) }
            }
        }
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
}
