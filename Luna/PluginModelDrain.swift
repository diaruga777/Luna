//
//  PluginModelDrain.swift
//  Luna
//
//  Adopts a plugin result handed off by the Safari extension.
//

import Foundation
import LunaHTMLClassification
import LunaIngest
import LunaModels
import LunaSaves
import LunaStorage
import UIKit

enum PluginModelDrain {

    /// Takes each queued result and applies it through the saves ingestor.
    static func run(
        productInfoBuilder: @escaping (ProductModel, URL?) -> ProductInfo,
        pendingStore: PendingPluginModelStore = .shared,
        store: SavesStore = .shared,
        ingestor: SavesIngestor = .shared
    ) {
        let rows = pendingStore.takeAll()
        guard !rows.isEmpty else { return }
        Task { @MainActor in
            for row in rows {
                await adopt(row, productInfoBuilder: productInfoBuilder, store: store, ingestor: ingestor)
            }
        }
    }

    @MainActor
    static func adopt(
        _ row: PendingPluginModel, productInfoBuilder: (ProductModel, URL?) -> ProductInfo,
        store: SavesStore, ingestor: SavesIngestor
    ) async {
        guard let url = URL(string: row.urlString) else { return }
        guard let data = row.modelJSON.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(PluginModel.self, from: data)
        else {
            await fallBackToNormalIngest(urlString: row.urlString, store: store, ingestor: ingestor)
            return
        }
        let model = decoded.resolvingRelativeURLs(against: url)
        let adopted: PluginAdoptedOutcome
        switch model {
        case let .article(article):
            guard let adopter = PluginModelAdopters.article else {
                await fallBackToNormalIngest(urlString: row.urlString, store: store, ingestor: ingestor)
                return
            }
            adopted = await adopter.adopt(article, url: url, page: .none, pluginID: row.pluginID)
        case let .product(product):
            guard let adopter = PluginModelAdopters.product else {
                await fallBackToNormalIngest(urlString: row.urlString, store: store, ingestor: ingestor)
                return
            }
            adopted = await adopter.adopt(product, url: url, pluginID: row.pluginID)
        }

        guard let outcome = PluginOutcomeMapping.outcome(
            from: adopted, productInfo: productInfoBuilder)
        else {
            await fallBackToNormalIngest(urlString: row.urlString, store: store, ingestor: ingestor)
            return
        }
        let reservation = store.reserveSaveAttempt(
            urlString: row.originalURLString ?? row.urlString, at: Date())
        _ = await ingestor.applyRescued(
            IngestResult(url: url, outcome: outcome, pluginID: row.pluginID),
            forItemID: reservation.item.id, interactive: false)
    }

    /// The Model could not be adopted (a decode failure, a declined outcome,
    /// no adopter for this kind). Re-entering as an ordinary URL keeps the save
    /// rather than losing it. Core keeps a plain link if no plugin handles it.
    @MainActor
    private static func fallBackToNormalIngest(
        urlString: String, store: SavesStore, ingestor: SavesIngestor
    ) async {
        guard let url = URL(string: urlString) else { return }
        let reservation = store.reserveSaveAttempt(urlString: url.absoluteString, at: Date())
        _ = await ingestor.ingest(reservation.item, allowsInteractivePrompt: false)
    }
}
