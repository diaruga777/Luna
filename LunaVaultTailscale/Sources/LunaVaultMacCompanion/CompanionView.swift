import SwiftUI
import CoreImage.CIFilterBuiltins
import LunaVaultBEP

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
    var checkYouTubeAudio: () async -> Bool
    @State private var checkingAudio = false
    @State private var audioCheckResult: String?
    @State private var copied = false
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
                if let issue = state.accessIssue {
                    Section("Folder Access") {
                        Text(issue).foregroundStyle(.secondary).textSelection(.enabled)
                        Button("Open Privacy & Security…", action: openPrivacy)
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
                Section("Settings") {
                    DisclosureGroup("Audio") {
                        Button(checkingAudio ? "Checking…" : "Check for YouTube Audio") {
                            checkingAudio = true
                            Task { @MainActor in
                                let available = await checkYouTubeAudio()
                                audioCheckResult = available ? "YouTube audio is available." : "YouTube audio isn’t available."
                                checkingAudio = false
                            }
                        }
                        .disabled(checkingAudio)
                        if let audioCheckResult { Text(audioCheckResult).foregroundStyle(.secondary) }
                    }
                }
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
