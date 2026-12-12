//
//  ExtensionRecoveryFileIntake.swift
//  LunaShareSurface
//

import Foundation
import LunaIngest
import LunaModels
import LunaStorage

/// The extensions' half of the Luna file intake seam: a recovery file shared
/// into the share or action extension can be saved from embedded content.
/// The extension queues any recipe for the app to replay. A file containing
/// only a recipe is applied when Luna comes to the foreground.
@MainActor
public final class ExtensionRecoveryFileIntake: LunaRecoveryFileHandling {

    public init() {}

    public func handleRecovery(_ file: LunaRecoveryFile, sourceURL: URL?) {
        guard let host = ShareViewController.activeSurface else { return }
        if let recipe = file.recipe {
            PendingRecoveryRecipeStore.shared.append(PendingRecoveryRecipe(
                pageURL: file.url, recipe: recipe, dateWritten: Date(),
                recoveryKind: file.content == nil ? file.kind : nil))
        }
        if file.content == nil, file.recipe != nil {
            host.completeSilently()
            return
        }
        Task { @MainActor in
            guard let outcome = await RecoveryContentAdoption.outcome(for: file) else {
                host.failOrComplete(L10n.string("LunaFile_recoveryNotAdoptedMessage"))
                return
            }
            if let record = LLMHandoffStore.shared.record(forURL: file.url.absoluteString) {
                LLMHandoffStore.shared.clear(id: record.id)
            }
            // The driver persists against an existing row. A file shared
            // straight into the extension has none — the save it recovers was
            // made on another surface, or never made at all.
            let store = SavesStore.shared
            if store.item(forURLString: file.url.absoluteString) == nil {
                _ = store.reserveSaveAttempt(
                    urlString: file.url.absoluteString, source: .shareSheet, at: Date())
            }
            ShareSurfaceDriver(host: host, store: store).present(outcome, url: file.url)
        }
    }
}
