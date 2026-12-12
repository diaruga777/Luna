import UIKit
import LunaMusicCore
import LunaMusicUI
import LunaVaultStore
import LunaVaultUI
import LunaVaultTailscale

@MainActor enum MusicVaultWiring {
    private static var runtime: VaultConnectedRuntime?
    private static var refreshTask: Task<Void, Never>?
    private static var podcastTask: Task<Void, Never>?
    static func install() {
        do {
            let store = try VaultFolderStore.production()
            let connection = try LunaMacConnection.makeRuntime(client: .music, store: store)
            runtime = connection
            try VaultMusicController.shared.configure(peer: { (try? store.peer()?.deviceID.description) ?? "" }, request: { data in
                try await connection.musicRequest(data)
            })
            MacPodcastController.shared.configure(peer: {
                guard let peer = try? store.peer(), peer.lastConnectedAt != nil else { return "" }
                return peer.deviceID.description
            }) { data in
                try await connection.musicRequest(data)
            }
            MusicSettings.connectionController = {
                let settings = LunaMacConnectionViewController(services: connection, client: .music) { code, network in
                    try await connection.pair(code: code, network: network)
                    async let podcasts: Void = MacPodcastController.shared.refresh()
                    await VaultMusicController.shared.refresh()
                    await podcasts
                }
                settings.title = "Luna Mac"
                return settings
            }
        } catch { MusicSettings.connectionError = error.localizedDescription }
    }
    static func foreground() {
        guard refreshTask == nil else { return }
        podcastTask = Task {
            while !Task.isCancelled {
                await MacPodcastController.shared.refresh()
                do { try await Task.sleep(for: .seconds(3)) } catch { break }
            }
        }
        refreshTask = Task {
            while !Task.isCancelled {
                await runtime?.reconnect()
                await VaultMusicController.shared.refresh()
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
            }
        }
    }
    static func background() {
        refreshTask?.cancel(); refreshTask = nil
        podcastTask?.cancel(); podcastTask = nil
        // Keep the paired transport alive for background audio/range requests.
    }
}
