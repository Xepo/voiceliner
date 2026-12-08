import Foundation

struct Outline: Identifiable, Hashable {
  let id: String
  var name: String
  var emoji: String
  var archived: Bool
  var dateCreated: Date
  var dateUpdated: Date

  init(row: SQLRow) {
    id = row.string("id") ?? ""
    name = row.string("name") ?? ""
    emoji = row.string("emoji") ?? defaultEmoji
    archived = row.bool("archived")
    dateCreated = Date(millis: row.int("date_created") ?? 0)
    dateUpdated = Date(millis: row.int("date_updated") ?? 0)
  }

  init(id: String, name: String, emoji: String) {
    self.id = id
    self.name = name
    self.emoji = emoji
    archived = false
    dateCreated = Date()
    dateUpdated = Date()
  }
}

struct Note: Identifiable, Hashable {
  let id: String
  var outlineId: String
  var parentNoteId: String?
  var filePath: String?
  var dateCreated: Date
  var isComplete: Bool = false
  var duration: TimeInterval?
  var transcript: String?
  var transcribed: Bool = false
  var color: Int?
  var latitude: Double?
  var longitude: Double?
  /// `position` as loaded from the db; only used to seed change tracking.
  var storedPosition: Int = 0

  init(id: String, outlineId: String, parentNoteId: String? = nil, filePath: String? = nil,
       dateCreated: Date = Date(), transcript: String? = nil, transcribed: Bool = false,
       color: Int? = nil) {
    self.id = id
    self.outlineId = outlineId
    self.parentNoteId = parentNoteId
    self.filePath = filePath
    self.dateCreated = dateCreated
    self.transcript = transcript
    self.transcribed = transcribed
    self.color = color
  }

  init(row: SQLRow) {
    id = row.string("id") ?? ""
    outlineId = row.string("outline_id") ?? ""
    parentNoteId = row.string("parent_note_id")
    filePath = row.string("file_path")
    dateCreated = Date(millis: row.int("date_created") ?? 0)
    isComplete = row.bool("is_complete")
    duration = row.int("duration").map { TimeInterval($0) / 1000 }
    transcript = row.string("transcript")
    transcribed = row.bool("transcribed")
    color = row.int("color")
    latitude = row.double("latitude")
    longitude = row.double("longitude")
    storedPosition = row.int("position") ?? 0
  }

  var hasLocation: Bool { latitude != nil && longitude != nil }

  /// Shown in place of a transcript ("Recording at 12/7/2026 10:39 PM").
  var infoString: String { "Recording at \(Formatters.shortDateTime.string(from: dateCreated))" }

  var displayText: String { transcript ?? infoString }
}

let defaultEmoji = "🔮"

private let emojiPool: [String] = emojiPoolSource.split(separator: " ").map(String.init)

/// A uniformly random emoji for a new outline: any emoji iOS can render outside the Smileys &
/// Emotion and People & Body groups (see EmojiPool.swift).
func randomEmoji() -> String { emojiPool.randomElement() ?? defaultEmoji }

extension Date {
  init(millis: Int) { self.init(timeIntervalSince1970: TimeInterval(millis) / 1000) }
  var millis: Int { Int((timeIntervalSince1970 * 1000).rounded()) }
}

enum Formatters {
  static let shortDateTime: DateFormatter = {
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate("yMd jm")
    return f
  }()
  static let shortDate: DateFormatter = {
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate("yMd")
    return f
  }()
  static let longDateTime: DateFormatter = {
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate("EEEE MMMM d y jms")
    return f
  }()
  static let relative: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .full
    return f
  }()

  static func timeAgo(_ date: Date) -> String {
    if abs(date.timeIntervalSinceNow) < 60 { return "a moment ago" }
    return relative.localizedString(for: date, relativeTo: Date())
  }
}
