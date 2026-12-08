import Foundation
import Observation
import SwiftUI

enum Route: Hashable {
  case notes(outlineId: String, scrollTo: String?)
  case settings
  case timeline
  case map(outlineId: String?)
  case transcriptionLanguage
}

/// App-wide state: database, audio, outline list, display preferences and navigation.
@MainActor
@Observable
final class AppModel {
  let db: AppDatabase
  let audio = AudioController()

  var path: [Route] = [] {
    didSet {
      // Remember which outline to reopen on launch (the outline list if the stack is empty).
      if path.isEmpty {
        defaults.removeObject(forKey: PrefKey.lastOutline)
      } else if let id = path.reversed().lazy.compactMap({ r -> String? in
        if case let .notes(id, _) = r { return id } else { return nil }
      }).first {
        defaults.set(id, forKey: PrefKey.lastOutline)
      }
    }
  }
  /// First-run language picker, shown before the outline list.
  var showSetup: Bool

  private(set) var outlines: [Outline] = []

  var showArchived: Bool { didSet { defaults.set(showArchived, forKey: PrefKey.showArchived) } }
  var showCompleted: Bool { didSet { defaults.set(showCompleted, forKey: PrefKey.showCompleted) } }
  var allowRetranscription: Bool {
    didSet { defaults.set(allowRetranscription, forKey: PrefKey.allowRetranscription) }
  }
  var shouldTranscribe: Bool { didSet { defaults.set(shouldTranscribe, forKey: PrefKey.shouldTranscribe) } }
  var shouldLocate: Bool { didSet { defaults.set(shouldLocate, forKey: PrefKey.shouldLocate) } }
  var locale: String { didSet { defaults.set(locale, forKey: PrefKey.locale) } }
  /// Keep the mic hot on the notes screen so recording starts instantly (with pre-roll).
  var warmMic: Bool { didSet { defaults.set(warmMic, forKey: PrefKey.warmMic) } }

  private let defaults = UserDefaults.standard

  init() {
    do {
      db = try AppDatabase()
    } catch {
      fatalError("could not open database: \(error)")
    }
    defaults.register(defaults: [
      PrefKey.shouldTranscribe: true,
      PrefKey.showCompleted: true,
      PrefKey.showArchived: false,
      PrefKey.allowRetranscription: false,
      PrefKey.shouldLocate: false,
      PrefKey.locale: "en",
      PrefKey.warmMic: true,
    ])
    showArchived = defaults.bool(forKey: PrefKey.showArchived)
    showCompleted = defaults.bool(forKey: PrefKey.showCompleted)
    allowRetranscription = defaults.bool(forKey: PrefKey.allowRetranscription)
    shouldTranscribe = defaults.bool(forKey: PrefKey.shouldTranscribe)
    shouldLocate = defaults.bool(forKey: PrefKey.shouldLocate)
    locale = defaults.string(forKey: PrefKey.locale) ?? "en"
    warmMic = defaults.bool(forKey: PrefKey.warmMic)
    showSetup = !defaults.bool(forKey: PrefKey.completedSetup)

    reloadOutlines()
    audio.load()
    // Download (first launch, ~600 MB) or load (~3 s Core ML compile) the model in the background
    // so the first transcription doesn't stall; progress shows in ModelStatusBanner.
    if shouldTranscribe { ParakeetTranscriber.warmUp(onlyIfDownloaded: false) }

    // Reopen the last outline, like the Flutter app's saved route.
    if !showSetup, let last = defaults.string(forKey: PrefKey.lastOutline),
       outlines.contains(where: { $0.id == last }) {
      path = [.notes(outlineId: last, scrollTo: nil)]
    }
  }

  func finishSetup() {
    defaults.set(true, forKey: PrefKey.completedSetup)
    showSetup = false
  }

  // MARK: Outlines

  func reloadOutlines() {
    outlines = db.outlines()
  }

  func outline(_ id: String) -> Outline? { outlines.first { $0.id == id } }

  @discardableResult
  func createOutline(name: String, emoji: String) -> Outline {
    let o = Outline(id: UUID().uuidString.lowercased(), name: name, emoji: emoji)
    db.insertOutline(o)
    outlines.insert(o, at: 0)
    return o
  }

  func renameOutline(_ id: String, name: String, emoji: String) {
    db.renameOutline(id, name: name, emoji: emoji)
    if let i = outlines.firstIndex(where: { $0.id == id }) {
      outlines[i].name = name
      outlines[i].emoji = emoji
      outlines[i].dateUpdated = Date()
    }
  }

  func toggleArchive(_ id: String) {
    guard let i = outlines.firstIndex(where: { $0.id == id }) else { return }
    outlines[i].archived.toggle()
    outlines[i].dateUpdated = Date()
    db.setArchived(id, outlines[i].archived)
  }

  func deleteOutline(_ id: String) {
    for note in db.notes(outlineId: id) {
      if let file = note.filePath { try? FileManager.default.removeItem(at: db.recordingURL(file)) }
    }
    db.deleteOutline(id)
    outlines.removeAll { $0.id == id }
  }

  // MARK: Navigation

  func openOutline(_ id: String, scrollTo noteId: String? = nil, replacingStack: Bool = false) {
    let route = Route.notes(outlineId: id, scrollTo: noteId)
    if replacingStack { path = [route] } else { path.append(route) }
  }
}
