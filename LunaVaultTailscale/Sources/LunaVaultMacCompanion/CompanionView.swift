import SwiftUI
import CoreImage.CIFilterBuiltins
import LunaVaultBEP
import LunaVaultMacPeer
import UniformTypeIdentifiers

@MainActor final class CompanionPresentation: ObservableObject {
    struct Snapshot: Equatable {
        var code: String?
        var pairingOpen = false
        var status = "Starting…"
        var paired = false
        var clients: [LunaMacClient] = []
        var folder = ""
        var accessIssue: String?
    }
    @Published var snapshot = Snapshot()
}

struct CompanionView: View {
    @ObservedObject var model: CompanionPresentation
    var copyCode: () -> Void
    var renewCode: () -> Void
    var chooseFolder: () -> Void
    var revealFolder: () -> Void
    var forgetConnection: () -> Void
    var openPrivacy: () -> Void
    let settings: AnyView?
    @State private var copied = false
    @State private var showingAccess = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var state: CompanionPresentation.Snapshot { model.snapshot }
    private var sharesFolder: Bool { state.clients.contains(.vault) || state.clients.contains(.music) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(Host.current().localizedName ?? "This Mac")
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(state.accessIssue == nil ? state.status : "Folder Access Needed")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 8)

            Form {
                Section {
                    LabeledContent {
                        Button("Check Folder Access…") { showingAccess = true }
                    } label: {
                        Label("Remote Commands", systemImage: "terminal")
                    }
                    if let issue = state.accessIssue {
                        Text(issue).foregroundStyle(.secondary).textSelection(.enabled)
                        Button("Open Files and Folders…", action: openPrivacy)
                    }
                }
                if !state.paired {
                    Section("Pair a Device") {
                        VStack(spacing: 12) {
                            if let code = state.code, state.pairingOpen {
                                PairingQRView(code: code)
                                Text("Scan with Luna Vault on your iPhone.")
                                    .foregroundStyle(.secondary)
                            } else if state.code != nil {
                                Button("Show Pairing Code", action: renewCode)
                            } else {
                                ProgressView().controlSize(.small)
                            }
                            copyButton
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                }
                if !state.clients.isEmpty {
                    Section("Apps") {
                        ForEach(state.clients, id: \.rawValue) { client in
                            Label(name(client), systemImage: symbol(client))
                                .padding(.vertical, 2)
                        }
                    }
                }
                if sharesFolder {
                    Section("Shared Folder") {
                        LabeledContent {
                            Button(action: revealFolder) {
                                Text((state.folder as NSString).lastPathComponent)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            .buttonStyle(.link)
                            .help(state.folder)
                            .accessibilityLabel("Open shared folder in Finder")
                        } label: { Label("Folder", systemImage: "folder") }
                        Button("Choose Folder…", action: chooseFolder)
                    }
                }
                settings
                if state.paired {
                    Section("Connection") {
                        DisclosureGroup("Pairing Code") {
                            copyButton.padding(.vertical, 4)
                        }
                        Button("Forget Connection…", role: .destructive, action: forgetConnection)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showingAccess) {
            CommandFolderAccessView(sharedFolder: state.paired ? state.folder : nil, openPrivacy: openPrivacy)
        }
    }

    private var copyButton: some View {
        Button {
            copyCode()
            withAnimation(reduceMotion ? nil : .smooth) { copied = true }
        } label: {
            Label(copied ? "Copied" : "Copy Pairing Code", systemImage: copied ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
        }
        .disabled(state.code == nil)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .smooth) { copied = false }
        }
    }

    private func name(_ client: LunaMacClient) -> String {
        switch client { case .vault: "Luna Vault"; case .music: "Luna Music" }
    }
    private func symbol(_ client: LunaMacClient) -> String {
        switch client { case .vault: "externaldrive"; case .music: "music.note" }
    }
}

private struct CommandFolderAccessView: View {
    @Environment(\.dismiss) private var dismiss
    let openPrivacy: () -> Void
    @State private var folders: [URL]
    @State private var results: [URL: Result<Void, Error>] = [:]
    @State private var checking: URL?
    @State private var task: Task<Void, Never>?
    @State private var choosing = false
    // An optional folder being off limits shouldn't flag the whole connection.
    @State private var access = CompanionFileAccess()

    init(sharedFolder: String?, openPrivacy: @escaping () -> Void) {
        self.openPrivacy = openPrivacy
        let home = FileManager.default.homeDirectoryForCurrentUser
        var urls = ["Documents", "Desktop", "Downloads"].map { home.appendingPathComponent($0, isDirectory: true) }
        if let sharedFolder, !sharedFolder.isEmpty {
            let url = URL(fileURLWithPath: sharedFolder, isDirectory: true)
            if !urls.contains(url) { urls.insert(url, at: 0) }
        }
        _folders = State(initialValue: urls)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Folder Access").font(.title2.bold())
            Text("Check the folders you use before you leave your Mac. macOS may ask for permission. Paired devices can run commands with the access you allow.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(folders, id: \.self) { folder in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Label((folder.path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                            .lineLimit(1).truncationMode(.middle).help(folder.path)
                        Spacer()
                        if checking == folder {
                            ProgressView().controlSize(.small)
                        } else if case .success = results[folder] {
                            Label("Readable", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        Button("Check") { check([folder]) }
                            .buttonStyle(.bordered)
                            .disabled(checking != nil)
                            .accessibilityLabel("Check \(folder.lastPathComponent)")
                    }
                    if case .failure(let error) = results[folder] {
                        Text(error.localizedDescription).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                .padding(.vertical, 4)
            }
            .listStyle(.bordered)
            HStack {
                Button("Add Folder…") { choosing = true }
                Button("Check All") { check(folders) }
                Spacer()
                Button("Files and Folders…", action: openPrivacy)
            }
            .disabled(checking != nil)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480, height: 420)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result, !folders.contains(url) { folders.append(url) }
        }
        .onDisappear { task?.cancel() }
    }

    private func check(_ urls: [URL]) {
        task = Task {
            defer { checking = nil }
            for url in urls {
                guard !Task.isCancelled else { return }
                checking = url
                results[url] = nil
                do {
                    try await access.checkDirectory(url)
                    results[url] = .success(())
                } catch {
                    results[url] = .failure(error)
                }
            }
        }
    }
}

struct PairingQRView: View {
    let code: String
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 190, height: 190)
        .task(id: code) { image = Self.image(for: code) }
    }

    static func image(for code: String) -> CGImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(code.utf8)
        guard let qr = generator.outputImage else { return nil }
        let bounds = qr.extent.insetBy(dx: -4, dy: -4)
        let background = CIImage(color: .white).cropped(to: bounds)
        let padded = qr.composited(over: background)
        return CIContext().createCGImage(padded, from: bounds)
    }
}
