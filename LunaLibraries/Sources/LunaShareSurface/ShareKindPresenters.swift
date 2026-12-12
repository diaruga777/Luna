//
//  ShareKindPresenters.swift
//  LunaShareSurface
//

import LunaHTMLClassification
import LunaIngest
import LunaModels
import LunaStorage
import UIKit

/// The reader mode an extension surface presents its in-sheet reader in.
/// Kind-neutral (extension chrome data, not reader code) so the host protocol
/// and `ActionReaderMode` persistence stay in LunaShareSurface while the reader
/// itself lives in the article-kind module (`ShareReaderViewController`,
/// LunaReaderUI).
public enum ExtensionReaderMode: String {
    case reader, rsvp, chunk

    public var readerMode: SavedItem.ReaderMode {
        switch self {
        case .reader: return .scroll
        case .rsvp: return .rsvp
        case .chunk: return .highlight
        }
    }

    public init(readerMode: SavedItem.ReaderMode) {
        switch readerMode {
        case .scroll: self = .reader
        case .rsvp: self = .rsvp
        case .highlight: self = .chunk
        // The action extension never persists a page archive, so its closest
        // equivalent is the standard local reader.
        case .original: self = .reader
        }
    }
}

/// Article-kind presentation for the extension surfaces: the in-sheet reader,
/// the archive-CAPTCHA reader, and the extension-context article-save extras
/// (audio script / web archive / cover thumbnail). Implemented by
/// `ExtensionArticlePresenter` (LunaReaderUI).
@MainActor
public protocol ShareArticlePresenting {
    /// The extension-context extras after an article save (the store write
    /// itself stays in the driver): heuristics-only audio script, best-effort
    /// web archive, and the cover thumbnail — all no-ops on empty `html`
    /// exactly as before.
    func persistArticleExtras(
        item: SavedItem, content: ArticleContent, html: String, url: URL,
        store: SavesStore)

    /// Presents the in-sheet article reader (action extension).
    func presentReader(url: URL, mode: ExtensionReaderMode, outcome: Outcome, host: ExtensionHost)

    /// Presents the archive-CAPTCHA reader for a paywalled article whose row
    /// (`itemID`) the driver has already marked `.needsCaptcha`.
    func presentArchive(url: URL, itemID: UUID, store: SavesStore, host: ExtensionHost)
}

/// Product-kind presentation for the extension surfaces: persist the tracker
/// and present the price-tracking editor. Implemented by
/// `ExtensionProductPresenter` (LunaPriceUI).
@MainActor
public protocol ShareProductPresenting {
    /// Persists the tracker for the classified product page (into the driver's
    /// `store`), then presents the SAME price-tracking editor as the main app
    /// in the host's modal chrome (`confirmSavedThenComplete` if there is no
    /// row to attach it to).
    func presentPriceEditor(product: ProductInfo, url: URL, store: SavesStore, host: ExtensionHost)
}

/// The per-kind extension-presenter registry, a mirror of
/// `IngestKindProcessors` (LunaIngest) and `IngestorKindHandlers` (LunaSaves).
/// Each extension target's principal class (`ShareEntry+*` / `ActionEntry+*`)
/// registers exactly the presenters its host app's kinds need, so
/// LunaShareSurface itself links no kind-specific module.
/// `ShareSurfaceDriver.present` consults this registry after the
/// `SurfaceSupport` gate. Reaching a registered kind with no presenter set is
/// a programming error, since the gate already dropped foreign kinds.
@MainActor
public enum ShareKindPresenters {
    public static var article: ShareArticlePresenting?
    public static var product: ShareProductPresenting?
}
