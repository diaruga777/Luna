import SwiftUI

public struct PodcastSettings: View {
    @State private var checkingAudio = false
    @State private var audioCheckResult: String?

    public init() {}

    public var body: some View {
        Section("Settings") {
            DisclosureGroup("Audio") {
                Button(checkingAudio ? "Checking…" : "Check for YouTube Audio") {
                    checkingAudio = true
                    Task { @MainActor in
                        let available = await CompanionYouTubeAudio.shared.refreshCapability()
                        audioCheckResult = available ? "YouTube audio is available." : "YouTube audio isn’t available."
                        checkingAudio = false
                    }
                }
                .disabled(checkingAudio)
                if let audioCheckResult { Text(audioCheckResult).foregroundStyle(.secondary) }
            }
        }
        .task { await CompanionYouTubeAudio.shared.refreshCapability() }
    }
}
