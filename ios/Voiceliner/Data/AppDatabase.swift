import Foundation
import os

private let log = Logger(subsystem: "com.dv.voiceliner2", category: "db")

/// Storage layout (Documents/, so it's in the iCloud device backup):
///   voiceliner.db           sqlite, schema below (notes ordered by `position` within an outline)
///   recordings/<id>.aac     AAC, one per voice note
///
/// The Flutter app's voice_outliner.db is left untouched; nothing is imported from it.
@MainActor
final class AppDatabase {
  static let schemaVersion = 1

  let db: SQLiteDB
  let recordingsDirectory: URL

  static var documentsDirectory: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  init() throws {
    let docs = Self.documentsDirectory
    recordingsDirectory = docs.appendingPathComponent("recordings", isDirectory: true)
    try? FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true)
    let path = docs.appendingPathComponent("voiceliner.db").path
    db = try SQLiteDB(path: path)
    try migrate()
  }

  func recordingURL(_ fileName: String) -> URL {
    recordingsDirectory.appendingPathComponent(fileName)
  }

  // MARK: - Schema

  private static let noteTable = """
    CREATE TABLE note (
      id TEXT PRIMARY KEY NOT NULL,
      outline_id TEXT NOT NULL,
      position INTEGER NOT NULL,
      parent_note_id TEXT,
      file_path TEXT,
      date_created INTEGER NOT NULL,
      is_complete INTEGER NOT NULL DEFAULT 0,
      duration INTEGER,
      transcript TEXT,
      transcribed INTEGER NOT NULL DEFAULT 1,
      color INTEGER,
      latitude REAL,
      longitude REAL
    );
    CREATE INDEX note_outline_position ON note(outline_id, position);
    CREATE INDEX note_date_created ON note(date_created);
    """

  private static let outlineTable = """
    CREATE TABLE outline (
      id TEXT PRIMARY KEY NOT NULL,
      name TEXT NOT NULL,
      emoji TEXT NOT NULL DEFAULT '\(defaultEmoji)',
      date_created INTEGER NOT NULL,
      date_updated INTEGER NOT NULL,
      archived INTEGER NOT NULL DEFAULT 0
    );
    """

  private func migrate() throws {
    if db.userVersion >= Self.schemaVersion { return }
    try db.transaction {
      try db.executeScript(Self.outlineTable)
      try db.executeScript(Self.noteTable)
    }
    db.userVersion = Self.schemaVersion
  }

  // MARK: - Outlines

  func outlines() -> [Outline] {
    let rows = (try? db.query("SELECT * FROM outline ORDER BY date_updated DESC")) ?? []
    return rows.map(Outline.init(row:))
  }

  func insertOutline(_ o: Outline) {
    run("INSERT INTO outline (id, name, emoji, date_created, date_updated, archived) VALUES (?, ?, ?, ?, ?, ?)",
        [o.id, o.name, o.emoji, o.dateCreated.millis, o.dateUpdated.millis, o.archived])
  }

  func renameOutline(_ id: String, name: String, emoji: String) {
    run("UPDATE outline SET name = ?, emoji = ?, date_updated = ? WHERE id = ?",
        [name, emoji, Date().millis, id])
  }

  func setArchived(_ id: String, _ archived: Bool) {
    run("UPDATE outline SET archived = ?, date_updated = ? WHERE id = ?", [archived, Date().millis, id])
  }

  func deleteOutline(_ id: String) {
    write {
      try db.execute("DELETE FROM note WHERE outline_id = ?", [id])
      try db.execute("DELETE FROM outline WHERE id = ?", [id])
    }
  }

  func touchOutline(_ id: String) {
    run("UPDATE outline SET date_updated = ? WHERE id = ?", [Date().millis, id])
  }

  // MARK: - Notes

  func notes(outlineId: String, uncompleteOnly: Bool = false) -> [Note] {
    let sql = "SELECT * FROM note WHERE outline_id = ?\(uncompleteOnly ? " AND is_complete = 0" : "") ORDER BY position"
    return ((try? db.query(sql, [outlineId])) ?? []).map(Note.init(row:))
  }

  func insertNote(_ n: Note, position: Int) {
    write {
      try db.execute(
        """
        INSERT INTO note (id, outline_id, position, parent_note_id, file_path, date_created, is_complete,
          duration, transcript, transcribed, color, latitude, longitude)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
        [n.id, n.outlineId, position, n.parentNoteId, n.filePath, n.dateCreated.millis, n.isComplete,
         n.duration.map { Int($0 * 1000) }, n.transcript, n.transcribed, n.color, n.latitude, n.longitude])
      try db.execute("UPDATE outline SET date_updated = ? WHERE id = ?", [Date().millis, n.outlineId])
    }
  }

  /// Writes every column except position.
  func updateNote(_ n: Note) {
    write {
      try db.execute(
        """
        UPDATE note SET outline_id = ?, parent_note_id = ?, file_path = ?, date_created = ?, is_complete = ?,
          duration = ?, transcript = ?, transcribed = ?, color = ?, latitude = ?, longitude = ?
        WHERE id = ?
        """,
        [n.outlineId, n.parentNoteId, n.filePath, n.dateCreated.millis, n.isComplete,
         n.duration.map { Int($0 * 1000) }, n.transcript, n.transcribed, n.color, n.latitude, n.longitude,
         n.id])
      try db.execute("UPDATE outline SET date_updated = ? WHERE id = ?", [Date().millis, n.outlineId])
    }
  }

  struct Link: Equatable {
    var position: Int
    var parentNoteId: String?
  }

  func updateLinks(outlineId: String, _ changes: [(id: String, link: Link)]) {
    guard !changes.isEmpty else { return }
    write {
      for c in changes {
        try db.execute("UPDATE note SET position = ?, parent_note_id = ? WHERE id = ?",
                       [c.link.position, c.link.parentNoteId, c.id])
      }
      try db.execute("UPDATE outline SET date_updated = ? WHERE id = ?", [Date().millis, outlineId])
    }
  }

  func deleteNote(_ id: String) {
    run("DELETE FROM note WHERE id = ?", [id])
  }

  /// Appends `notes` (in order) to the end of another outline.
  func moveNotes(_ notes: [Note], to outlineId: String) {
    write {
      let maxPos = try db.query("SELECT MAX(position) AS m FROM note WHERE outline_id = ?", [outlineId])
        .first?.int("m") ?? -1
      for (i, n) in notes.enumerated() {
        try db.execute("UPDATE note SET outline_id = ?, position = ?, parent_note_id = ? WHERE id = ?",
                       [outlineId, maxPos + 1 + i, n.parentNoteId, n.id])
      }
      if let from = notes.first?.outlineId {
        try db.execute("UPDATE outline SET date_updated = ? WHERE id = ?", [Date().millis, from])
      }
      try db.execute("UPDATE outline SET date_updated = ? WHERE id = ?", [Date().millis, outlineId])
    }
  }

  func searchNotes(_ query: String, uncompleteOnly: Bool) -> [Note] {
    let sql = "SELECT * FROM note WHERE \(uncompleteOnly ? "is_complete = 0 AND " : "")transcript IS NOT NULL AND transcript LIKE ? ORDER BY outline_id, position"
    return ((try? db.query(sql, ["%\(query)%"])) ?? []).map(Note.init(row:))
  }

  func searchOutlines(_ query: String, unarchivedOnly: Bool) -> [Outline] {
    let sql = "SELECT * FROM outline WHERE \(unarchivedOnly ? "archived = 0 AND " : "")name LIKE ? ORDER BY date_updated DESC"
    return ((try? db.query(sql, ["%\(query)%"])) ?? []).map(Outline.init(row:))
  }

  /// Every note, oldest first.
  func timeline() -> [Note] {
    ((try? db.query("SELECT * FROM note ORDER BY date_created ASC")) ?? []).map(Note.init(row:))
  }

  /// Uncompleted notes with a location, outside archived outlines.
  func locatedNotes(outlineId: String?) -> [Note] {
    let rows: [SQLRow]
    if let outlineId {
      rows = (try? db.query(
        "SELECT * FROM note WHERE outline_id = ? AND is_complete = 0 AND latitude IS NOT NULL AND longitude IS NOT NULL ORDER BY position",
        [outlineId])) ?? []
    } else {
      rows = (try? db.query(
        """
        SELECT * FROM note WHERE is_complete = 0 AND latitude IS NOT NULL AND longitude IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM outline WHERE id = note.outline_id AND archived = 1)
        ORDER BY date_created
        """)) ?? []
    }
    return rows.map(Note.init(row:))
  }

  // MARK: - Helpers

  private func run(_ sql: String, _ args: [Any?]) {
    do { try db.execute(sql, args) } catch { log.error("\(String(describing: error))") }
  }

  private func write(_ body: () throws -> Void) {
    do { try db.transaction(body) } catch { log.error("\(String(describing: error))") }
  }
}
