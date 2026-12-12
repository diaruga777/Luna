import Foundation
import LunaStorage

public struct KeyboardSavedLink: Equatable {
  public let id: String
  public let title: String
  public let url: String
  public let isVideo: Bool
  public let date: Date
}

public extension KeyboardStore {
  func recentLinks(limit: Int = 12, query: String = "") throws -> [KeyboardSavedLink] {
    try saves.keyboardRead { db in
      var result: [KeyboardSavedLink] = []
      let hasLegacyRows = try db.scalarInt(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='media_saves'") == 1
      let select = hasLegacyRows ? """
        SELECT s.id, COALESCE(m.title,s.title,s.url_string),s.url_string,
               CASE WHEN m.kind='video' THEN 1 ELSE 0 END, s.date_added
        FROM saves s LEFT JOIN media_saves m ON m.save_id=s.id
        WHERE (m.save_id IS NULL OR m.archived_at IS NULL)
        """ : """
        SELECT s.id, COALESCE(s.title,s.url_string),s.url_string,0,s.date_added
        FROM saves s WHERE 1
        """
      let title = hasLegacyRows ? "COALESCE(m.title,s.title,s.url_string)" : "COALESCE(s.title,s.url_string)"
      try db.query(
        """
        \(select)
        AND s.archived_at IS NULL AND (s.url_string LIKE 'https://%' OR s.url_string LIKE 'http://%')
        AND (? = '' OR instr(lower(\(title)),?)>0 OR instr(lower(s.url_string),?)>0)
        ORDER BY s.date_added DESC,s.id LIMIT ?
        """, {
          let query = String(query.lowercased().prefix(128))
          try $0.bind(1, query); try $0.bind(2, query); try $0.bind(3, query)
          try $0.bind(4, max(1, min(limit, 30)))
        }
      ) { row in
        guard let id = row.string(0), let title = row.string(1), let url = row.string(2) else {
          return
        }
        result.append(
          .init(
            id: id, title: title, url: url, isVideo: row.int64(3) == 1,
            date: Date(timeIntervalSinceReferenceDate: row.double(4) ?? 0)))
      }
      return result
    }
  }
}
