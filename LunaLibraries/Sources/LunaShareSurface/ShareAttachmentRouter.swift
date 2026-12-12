//
//  ShareAttachmentRouter.swift
//  LunaShareSurface
//

import LunaModels
import UniformTypeIdentifiers

/// Which incoming attachment a share/action extension consumes, and how.
public enum ShareAttachmentRoute: Equatable {
    /// A genuine web link at `index` — load it as a URL.
    case webURL(index: Int)
    /// A shared FILE at `index`, imported as a document of `type`.
    case document(index: Int, type: UTType)
    /// A Luna file at `index`, advertised as `typeIdentifier`
    /// (`claudedocs/luna-file.md`): read as text and dispatched through
    /// `LunaFileIntake`, never stored as a document.
    ///
    /// The identifier is carried as a STRING because it is also what
    /// `loadFileRepresentation` takes, and because a `UTType` exists only
    /// while an app that declares it is installed — the match below is by
    /// identifier, so a file still routes here on a device whose type
    /// database has not caught up.
    case lunaFile(index: Int, typeIdentifier: String)
    /// An in-memory TEXT payload at `index` (text the host typed out rather than
    /// a text FILE): a link inside it is the share, and wins over importing the
    /// text itself.
    case text(index: Int)
    /// Nothing readable was shared.
    case unsupported

    /// Compact form for the extension's diagnostic line.
    public var diagnosticLabel: String {
        switch self {
        case let .webURL(index): return "url@\(index)"
        case let .document(index, type): return "document@\(index)(\(type.identifier))"
        case let .lunaFile(index, identifier): return "lunafile@\(index)(\(identifier))"
        case let .text(index): return "text@\(index)"
        case .unsupported: return "unsupported"
        }
    }
}

/// Decides which shared attachment the extension surfaces consume, from what
/// the providers advertise (`registeredTypeIdentifiers`), never from their
/// loaded values. This decision is pure and value-typed, so it is
/// unit-testable without a share sheet (`NSExtensionContext` has no test
/// seam), and identical in the share and action extensions, which share one
/// `ShareViewController`.
public enum ShareAttachmentRouter {

    /// Word Open XML — the `.docx` Luna itself exports. No `UTType` constant.
    public static let docx = UTType("org.openxmlformats.wordprocessingml.document")

    /// The Luna file types this app opens, most specific first
    /// (`LunaApp.acceptedFileTypeIdentifiers`).
    public static var lunaFileTypeIdentifiers: [String] {
        LunaApp.current.acceptedFileTypeIdentifiers
    }

    /// Document file types accepted from the share sheet, most specific
    /// first. The first match wins, and `.html` conforms to `.text`, so
    /// putting the supertype first would import a saved web page as a wall
    /// of raw markup. `.text` (public.text) still catches the tail: .txt,
    /// .md/.markdown, and most source or plain-text formats.
    ///
    /// EPUB and `.docx` are the two formats Luna already exports, so a
    /// piece that left Luna to be read or edited elsewhere can be shared
    /// back in.
    public static let documentTypes: [UTType] =
        ([.pdf, .epub, docx, .rtf, .html, .plainText, .text] as [UTType?]).compactMap { $0 }

    /// The document types that are just text, so an in-memory payload of one
    /// counts as a text share rather than a file. `.rtf` stays a document
    /// either way, since rich text carries formatting a link extraction
    /// would throw away.
    ///
    /// `.html` belongs here only for the in-memory case — that is the whole
    /// reason this list exists separately from `documentTypes`. A host that
    /// hands over an HTML rendering of a link is sharing the link, while an
    /// HTML file is a saved page and imports as one.
    private static let textTypes: [UTType] = [.html, .plainText, .text]

    /// The route for `providerTypes` — each provider's registered type
    /// identifiers, in the order the host delivered them.
    ///
    /// A web link is matched first, because a link item may also advertise
    /// a plain-text rendering of the same link and must not be mistaken for
    /// a text document. A shared file (PDF, .txt) advertises its file URL,
    /// so it is excluded from that first pass and imported as a document
    /// instead. Without that exclusion, the URL branch would grab it, see a
    /// non-http `file://` URL, and silently drop it. Plain text that is not
    /// a file routes to `.text`, where a link inside it wins over the text
    /// itself.
    public static func route(providerTypes: [[String]]) -> ShareAttachmentRoute {
        // Match the custom data type before generic URL/document routes,
        // including providers that also advertise a legacy text representation.
        if let match = firstLunaFile(in: providerTypes) {
            return .lunaFile(index: match.index, typeIdentifier: match.identifier)
        }
        if let index = providerTypes.firstIndex(where: isWebLink) {
            return .webURL(index: index)
        }
        for (index, types) in providerTypes.enumerated() {
            guard let type = documentTypes.first(where: { conforms(types, to: $0) })
            else { continue }
            if textTypes.contains(type), !conforms(types, to: .fileURL) {
                return .text(index: index)
            }
            return .document(index: index, type: type)
        }
        // A file URL with an unrecognized content type: `handleURL`'s
        // file-URL leg still imports it as a document.
        if let index = providerTypes.firstIndex(where: { conforms($0, to: .url) }) {
            return .webURL(index: index)
        }
        return .unsupported
    }

    /// The first provider advertising a Luna file type this app opens, and
    /// which type it is. Identifiers are compared as strings rather than
    /// resolved to `UTType`s: a type resolves only while an app that EXPORTS
    /// it is installed, and a Luna file must route here either way.
    private static func firstLunaFile(
        in providerTypes: [[String]]
    ) -> (index: Int, identifier: String)? {
        let accepted = lunaFileTypeIdentifiers
        for (index, types) in providerTypes.enumerated() {
            for identifier in accepted
            where types.contains(where: { $0.caseInsensitiveCompare(identifier) == .orderedSame }) {
                return (index, identifier)
            }
        }
        return nil
    }

    /// The identifier a `.text` payload should be loaded with: the text type
    /// the provider itself advertises (`public.plain-text`,
    /// `public.utf8-plain-text`, …), falling back to the generic
    /// `public.text` it merely conforms to. Coercion between the two is the
    /// host's option, not a promise.
    public static func textTypeIdentifier(among types: [String]) -> String {
        types.first { UTType($0)?.conforms(to: .text) ?? false } ?? UTType.text.identifier
    }

    /// Ask for the registered representation. Some hosts vend a URL subtype
    /// without also registering a load handler under public.url.
    static func urlTypeIdentifier(among types: [String]) -> String {
        if types.contains(UTType.url.identifier) { return UTType.url.identifier }
        return types.first { UTType($0)?.conforms(to: .url) ?? false } ?? UTType.url.identifier
    }

    /// True when a provider advertises a web link: `public.url` without
    /// being a `public.file-url`.
    ///
    /// The `public.file-url` exclusion is what separates a link from a
    /// file, not "advertises no document type". A host can register one
    /// provider for both the link and a plain-text rendering of it.
    /// Treating that provider as a text document would save a shared video
    /// as a `.txt` file, which then drops out of Luna Downloader as
    /// Reader-owned content.
    private static func isWebLink(_ types: [String]) -> Bool {
        conforms(types, to: .url) && !conforms(types, to: .fileURL)
    }

    /// Whether any advertised identifier conforms to `type` — the pure
    /// equivalent of `NSItemProvider.hasItemConformingToTypeIdentifier`.
    private static func conforms(_ types: [String], to type: UTType) -> Bool {
        types.contains { UTType($0)?.conforms(to: type) ?? false }
    }
}
