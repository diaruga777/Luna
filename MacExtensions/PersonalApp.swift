import LunaVaultMacPeer
import PodcastCommand
import SwiftUI
import VideoCommand

@main @MainActor
enum PersonalApp {
    static func main() {
        var commands = CompanionCommandRegistry()
        PodcastCommand.register(in: &commands)
        VideoCommand.register(in: &commands)
        LunaVaultCompanionApp.run(commands: commands, settings: AnyView(PodcastSettings()))
    }
}
