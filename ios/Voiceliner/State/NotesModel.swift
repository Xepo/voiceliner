import Foundation
import Observation
import SwiftUI

/// One outline's notes, in display order. `notes` is the single source of truth; each mutation
/// persists only the rows whose position/parent actually changed.
@MainActor
@Observable
final class NotesModel {
  let outlineId: String
  private let app: AppModel
  private var db: AppDatabase { app.db }
  private var audio: AudioController { app.audio }

  private(set) var notes: [Note] = [] { didSet { reindex() } }
  private(set) var depthById: [String: Int] = [:]
  private var indexById: [String: Int] = [:]
  /// Last persisted (position, parent) per note.
  private var persisted: [String: AppDatabase.Link] = [:]

  var currentlyExpandedId: String?
  private(set) var currentlyPlayingOrRecordingId: String?
  private var recordingNote: Note?
  private(set) var transcribingIds: Set<String> = []
  /// Bumped when a note is appended at the bottom, so the list scrolls to it.
  private(set) var scrollToBottomToken = 0

  /// Set when the user taps below the notes: the id of the then-last note, whose 2-minute
  /// follow-up is skipped so the next note lands at root level. Lapses once another note is added.
  private var followUpSkippedAfter: String?

  private var transcriptionChain: Task<Void, Never>?

  /// Live preview of the recording in progress.
  private(set) var liveTranscript = ""
  /// Last live preview of a just-stopped recording, shown until the full-file pass lands.
  private(set) var provisional: [String: String] = [:]
  private var liveTask: Task<Void, Never>?

  init(outlineId: String, app: AppModel) {
    self.outlineId = outlineId
    self.app = app
    notes = db.notes(outlineId: outlineId)
    reindex()
    for n in notes { persisted[n.id] = .init(position: n.storedPosition, parentNoteId: n.parentNoteId) }
    // Interrupted recordings or gaps from deletes: normalize positions once.
    persistLinks()
    queuePendingTranscriptions()
  }

  // MARK: Derived

  private func reindex() {
    indexById = Dictionary(uniqueKeysWithValues: notes.enumerated().map { ($1.id, $0) })
    var depths: [String: Int] = [:]
    func depth(_ note: Note) -> Int {
      if let d = depths[note.id] { return d }
      var d = 0
      var parent = note.parentNoteId
      var seen: Set<String> = [note.id]
      while let p = parent, d < 8, !seen.contains(p) {
        d += 1
        seen.insert(p)
        parent = indexById[p].map { notes[$0].parentNoteId } ?? nil
      }
      depths[note.id] = d
      return d
    }
    for n in notes { _ = depth(n) }
    depthById = depths
  }

  func depth(of note: Note) -> Int { depthById[note.id] ?? 0 }
  func index(of id: String) -> Int? { indexById[id] }
  func note(_ id: String) -> Note? { indexById[id].map { notes[$0] } }

  func visibleNotes(showCompleted: Bool) -> [Note] {
    showCompleted ? notes : notes.filter { !$0.isComplete }
  }

  func isTranscribing(_ note: Note) -> Bool {
    app.shouldTranscribe && !note.transcribed
  }

  // MARK: Persistence

  private func persistLinks() {
    var changes: [(id: String, link: AppDatabase.Link)] = []
    for (i, n) in notes.enumerated() {
      let link = AppDatabase.Link(position: i, parentNoteId: n.parentNoteId)
      if persisted[n.id] != link {
        changes.append((n.id, link))
        persisted[n.id] = link
      }
    }
    db.updateLinks(outlineId: outlineId, changes)
  }

  private func update(_ id: String, _ mutate: (inout Note) -> Void) {
    guard let i = indexById[id] else { return }
    mutate(&notes[i])
    db.updateNote(notes[i])
  }

  // MARK: Creating

  /// With a note expanded, new notes become its last child: inserted after its whole subtree, so
  /// successive notes stay in the order they were made.
  private func insertionParentAndIndex() -> (parent: String?, index: Int)? {
    guard let expandedId = currentlyExpandedId, let i = indexById[expandedId], !notes[i].isComplete
    else { return nil }
    var end = i + 1
    while end < notes.count, isDescendant(notes[end], of: expandedId) { end += 1 }
    return (expandedId, end)
  }

  /// A recording started within 2 minutes of the last note joins it as a sibling.
  private func followUpParent(at now: Date) -> String? {
    guard let last = notes.last, last.id != followUpSkippedAfter,
          now.timeIntervalSince(last.dateCreated) < 120, !last.isComplete
    else { return nil }
    return last.parentNoteId
  }

  /// Where the next recording will land, for the insertion marker: the index in `notes` it'll be
  /// inserted at and the depth it'll have.
  func nextRecordingSlot(at now: Date) -> (index: Int, depth: Int) {
    if let ins = insertionParentAndIndex(), let parent = ins.parent, let p = note(parent) {
      return (ins.index, depth(of: p) + 1)
    }
    // A follow-up sits at the last note's level (its parent is the last note's parent).
    if followUpParent(at: now) != nil, let last = notes.last { return (notes.count, depth(of: last)) }
    return (notes.count, 0)
  }

  /// Tapping below the notes: the next note goes at the bottom, fully left (no selected parent,
  /// no follow-up of the last note).
  func insertNextAtBottomRoot() {
    currentlyExpandedId = nil
    followUpSkippedAfter = notes.last?.id
  }

  func createTextNote(_ text: String, color: Int) {
    var note = Note(id: UUID().uuidString.lowercased(), outlineId: outlineId, transcript: text,
                    transcribed: true, color: color)
    let appendAtBottom: Bool
    if let ins = insertionParentAndIndex() {
      note.parentNoteId = ins.parent
      notes.insert(note, at: ins.index)
      appendAtBottom = false
    } else {
      notes.append(note)
      appendAtBottom = true
    }
    let pos = indexById[note.id] ?? notes.count - 1
    db.insertNote(note, position: pos)
    persisted[note.id] = .init(position: pos, parentNoteId: note.parentNoteId)
    persistLinks()
    if appendAtBottom { scrollToBottomToken += 1 }
    attachLocation(note.id)
  }

  /// `touchUptime`: when the finger landed (systemUptime clock), for the start-latency readout.
  func startRecording(touchUptime: TimeInterval? = nil) {
    guard currentlyPlayingOrRecordingId == nil, audio.state == .ready else { return }
    let id = UUID().uuidString.lowercased()
    // A follow-up recorded within 2 minutes of the last note joins it as a sibling.
    let note = Note(id: id, outlineId: outlineId, parentNoteId: followUpParent(at: Date()),
                    filePath: "\(id).m4a")
    Haptics.impact()
    // Returns immediately; the mic comes up on the audio queue.
    let started = audio.startRecording(to: db.recordingURL(note.filePath!), touchUptime: touchUptime) {
      [weak self] in self?.recordingFailedToStart(id)
    }
    guard started else { return }
    recordingNote = note
    currentlyPlayingOrRecordingId = id
    startLiveTranscription()
  }

  /// While recording, re-transcribes the audio so far every ~1.2 s (Parakeet runs far faster than
  /// realtime on the Neural Engine). Only runs once the model is loaded; never triggers a download.
  private func startLiveTranscription() {
    liveTask?.cancel()
    liveTranscript = ""
    guard app.shouldTranscribe else { return }
    let minSamples = Int(EngineRecorder.asrSampleRate * 0.6)
    let maxSamples = Int(EngineRecorder.asrSampleRate * 120)
    liveTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(1200))
        guard let self, !Task.isCancelled, self.audio.isRecording else { return }
        guard await ParakeetTranscriber.shared.isLoaded else { continue }
        var samples = self.audio.liveSamples()
        guard samples.count >= minSamples else { continue }
        if samples.count > maxSamples { samples = Array(samples.suffix(maxSamples)) }
        let text = try? await ParakeetTranscriber.shared.transcribe(samples: samples, locale: self.app.locale)
        if let text, !text.isEmpty, !Task.isCancelled, self.audio.isRecording {
          self.liveTranscript = text
        }
      }
    }
  }

  private func stopLiveTranscription() -> String {
    liveTask?.cancel()
    liveTask = nil
    let text = liveTranscript
    liveTranscript = ""
    return text
  }

  private func recordingFailedToStart(_ id: String) {
    guard let note = recordingNote, note.id == id else { return }
    _ = stopLiveTranscription()
    recordingNote = nil
    currentlyPlayingOrRecordingId = nil
    if let file = note.filePath { try? FileManager.default.removeItem(at: db.recordingURL(file)) }
  }

  func setContinuousRecording() { audio.setContinuousRecording() }

  func cancelRecording() {
    guard let note = recordingNote else {
      if audio.isRecording { audio.stopRecording() }
      return
    }
    audio.stopRecording()
    _ = stopLiveTranscription()
    recordingNote = nil
    currentlyPlayingOrRecordingId = nil
    if let file = note.filePath { try? FileManager.default.removeItem(at: db.recordingURL(file)) }
  }

  func stopRecording(color: Int) {
    guard var note = recordingNote else {
      if audio.isRecording { audio.stopRecording() }
      return
    }
    let duration = audio.stopRecording()
    let preview = stopLiveTranscription()
    recordingNote = nil
    currentlyPlayingOrRecordingId = nil
    // Under a second of actual audio is a stray press, not a note. (Measured on the recording,
    // so a quick tap into hands-free mode isn't affected.)
    if duration < Self.minimumDuration {
      if let file = note.filePath { try? FileManager.default.removeItem(at: db.recordingURL(file)) }
      return
    }
    if !preview.isEmpty { provisional[note.id] = preview }
    note.color = color
    note.duration = duration
    Haptics.impact()

    var appendAtBottom = true
    if let ins = insertionParentAndIndex() {
      note.parentNoteId = ins.parent
      notes.insert(note, at: ins.index)
      appendAtBottom = false
    } else {
      notes.append(note)
    }
    let pos = indexById[note.id] ?? notes.count - 1
    db.insertNote(note, position: pos)
    persisted[note.id] = .init(position: pos, parentNoteId: note.parentNoteId)
    persistLinks()
    if appendAtBottom { scrollToBottomToken += 1 }
    attachLocation(note.id)
    if app.shouldTranscribe { enqueueTranscription(note.id) }
  }

  private func attachLocation(_ id: String) {
    guard app.shouldLocate else { return }
    Task {
      guard let loc = await LocationProvider.shared.currentLocation() else { return }
      update(id) {
        $0.latitude = loc.coordinate.latitude
        $0.longitude = loc.coordinate.longitude
      }
    }
  }

  // MARK: Transcription (serial, so the model only ever runs one file at a time)

  private func queuePendingTranscriptions() {
    guard app.shouldTranscribe else { return }
    for n in notes where !n.transcribed && n.filePath != nil { enqueueTranscription(n.id) }
  }

  func retranscribe(_ note: Note) {
    Toaster.shared.show("Re-transcribing...")
    enqueueTranscription(note.id)
  }

  private func enqueueTranscription(_ id: String) {
    let previous = transcriptionChain
    transcribingIds.insert(id)
    transcriptionChain = Task { [weak self] in
      await previous?.value
      await self?.transcribe(id)
    }
  }

  private func transcribe(_ id: String) async {
    defer { transcribingIds.remove(id) }
    guard let note = self.note(id), let file = note.filePath else { return }
    let url = db.recordingURL(file)
    var text: String?
    do {
      text = try await ParakeetTranscriber.shared.transcribe(url: url, locale: app.locale)
    } catch {
      Toaster.shared.show("Could not get speech")
    }
    update(id) {
      $0.transcribed = true
      $0.transcript = (text?.isEmpty ?? true) ? provisional[id] : text
    }
    provisional[id] = nil
  }

  // MARK: Playback

  func togglePlay(_ note: Note) {
    if currentlyPlayingOrRecordingId != nil {
      if !audio.isRecording {
        audio.stopPlaying()
        currentlyPlayingOrRecordingId = nil
      }
      return
    }
    guard let file = note.filePath else { return }
    if let expanded = currentlyExpandedId, expanded != note.id { currentlyExpandedId = nil }
    currentlyPlayingOrRecordingId = note.id
    audio.play(url: db.recordingURL(file)) { [weak self] in
      guard let self, self.currentlyPlayingOrRecordingId == note.id else { return }
      self.currentlyPlayingOrRecordingId = nil
    }
  }

  /// The record bar's stop button while a note plays.
  func stopPlayback() {
    guard audio.state == .playing else { return }
    audio.stopPlaying()
    currentlyPlayingOrRecordingId = nil
  }

  /// Recordings with less audio than this are discarded on stop.
  static let minimumDuration: TimeInterval = 1.0

  /// iOS doesn't let the app record in the background, so save what's there instead of leaving
  /// a recording that can't capture anything.
  func appDidEnterBackground() {
    if audio.isRecording { stopRecording(color: 0) }
    stopPlayback()
  }

  func stopAll() {
    if audio.state == .recordingContinuously { stopRecording(color: 0) }
    stopPlayback()
  }

  // MARK: Editing

  func toggleExpanded(_ note: Note) {
    currentlyExpandedId = currentlyExpandedId == note.id ? nil : note.id
  }

  func setTranscript(_ note: Note, _ text: String) {
    update(note.id) {
      $0.transcript = text
      $0.transcribed = true
    }
  }

  func setColor(_ note: Note, _ color: Int) {
    update(note.id) { $0.color = color }
  }

  /// Completing a note completes (or un-completes) its whole subtree.
  func setComplete(_ note: Note, _ complete: Bool) {
    for n in notes where n.id == note.id || isDescendant(n, of: note.id) {
      update(n.id) { $0.isComplete = complete }
      if complete && n.id != note.id && currentlyExpandedId == n.id { currentlyExpandedId = nil }
    }
  }

  func isDescendant(_ candidate: Note, of ancestorId: String) -> Bool {
    var parent = candidate.parentNoteId
    var hops = 0
    while let p = parent, hops < 16 {
      if p == ancestorId { return true }
      parent = note(p)?.parentNoteId
      hops += 1
    }
    return false
  }

  func canIndent(_ note: Note) -> Bool { (indexById[note.id] ?? 0) > 0 }

  /// Swipe right: become a child of the previous note (or of its parent, if it's nested).
  func indent(_ note: Note) {
    guard let i = indexById[note.id], i > 0 else { return }
    let prev = notes[i - 1]
    let newParent: String
    if note.parentNoteId == nil {
      newParent = prev.parentNoteId ?? prev.id
    } else {
      newParent = prev.id
    }
    guard newParent != note.id else { return }
    notes[i].parentNoteId = newParent
    persistLinks()
  }

  /// Swipe left: move up one level; later siblings become this note's children's peers.
  func outdent(_ note: Note) {
    guard let i = indexById[note.id], i > 0 else { return }
    let oldParent = note.parentNoteId
    let grandParent = oldParent.flatMap { self.note($0)?.parentNoteId }
    var all = notes
    for j in all.indices where j > i && all[j].parentNoteId == oldParent {
      all[j].parentNoteId = grandParent
    }
    all[i].parentNoteId = grandParent
    notes = all
    persistLinks()
  }

  /// Drag-reorder. `source`/`destination` are indexes into the visible (possibly filtered) list.
  func move(visible: [Note], from source: IndexSet, to destination: Int) {
    guard let s = source.first, s < visible.count else { return }
    let moving = visible[s]
    guard let from = indexById[moving.id] else { return }
    // "Insert before" index in the full list.
    var to = destination < visible.count ? (indexById[visible[destination].id] ?? notes.count) : notes.count
    if to == from || to == from + 1 { return }
    Haptics.impact()
    var all = notes
    var note = all.remove(at: from)
    if to > from { to -= 1 }
    note.parentNoteId = nil
    // Dropped above a nested note: join its level.
    if to > 0, to < all.count, let p = all[to].parentNoteId, p != note.id { note.parentNoteId = p }
    all.insert(note, at: to)
    for j in all.indices where all[j].parentNoteId == note.id { all[j].parentNoteId = nil }
    currentlyExpandedId = nil
    notes = all
    persistLinks()
  }

  func delete(_ note: Note) {
    if currentlyExpandedId == note.id { currentlyExpandedId = nil }
    if currentlyPlayingOrRecordingId == note.id {
      audio.stopPlaying()
      currentlyPlayingOrRecordingId = nil
    }
    if let file = note.filePath { try? FileManager.default.removeItem(at: db.recordingURL(file)) }
    var all = notes
    all.removeAll { $0.id == note.id }
    for j in all.indices where all[j].parentNoteId == note.id { all[j].parentNoteId = note.parentNoteId }
    notes = all
    persisted[note.id] = nil
    db.deleteNote(note.id)
    persistLinks()
  }

  /// Moves a note and its descendants to the end of another outline.
  func move(_ note: Note, toOutline target: String) {
    if currentlyExpandedId == note.id { currentlyExpandedId = nil }
    if currentlyPlayingOrRecordingId == note.id {
      audio.stopPlaying()
      currentlyPlayingOrRecordingId = nil
    }
    var group: [Note] = []
    var rest: [Note] = []
    for n in notes {
      if n.id == note.id {
        var root = n
        root.parentNoteId = nil
        group.append(root)
      } else if isDescendant(n, of: note.id) {
        group.append(n)
      } else {
        rest.append(n)
      }
    }
    for n in group { persisted[n.id] = nil }
    db.moveNotes(group, to: target)
    notes = rest
    persistLinks()
    app.reloadOutlines()
  }

  // MARK: Export

  struct ExportOptions {
    /// Logseq outline: every note a `- ` block, tab-nested, journal-link dates, no heading.
    var logseq = UserDefaults.standard.bool(forKey: PrefKey.exportLogseq)
    var toFile = false
    var includeCheckboxes = false
    var includeDate = false
    var exportAudio = false
    var linkAudio = false
  }

  func exportItems(outline: Outline, options o: ExportOptions) -> ShareItems {
    UserDefaults.standard.set(o.logseq, forKey: PrefKey.exportLogseq)
    let contents = o.logseq ? logseqText(outline: outline, options: o) : markdownText(outline: outline, options: o)
    return shareItems(contents: contents, outline: outline, options: o)
  }

  /// Logseq's default journal title format, e.g. "Dec 8th, 2026", so dates link to journal pages.
  static func logseqDate(_ date: Date) -> String {
    let cal = Calendar(identifier: .gregorian)
    let day = cal.component(.day, from: date)
    let suffix: String
    switch day {
    case 11, 12, 13: suffix = "th"
    default:
      switch day % 10 {
      case 1: suffix = "st"
      case 2: suffix = "nd"
      case 3: suffix = "rd"
      default: suffix = "th"
      }
    }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = cal
    f.dateFormat = "MMM"
    let month = f.string(from: date)
    return "\(month) \(day)\(suffix), \(cal.component(.year, from: date))"
  }

  private func logseqText(outline: Outline, options o: ExportOptions) -> String {
    // Pasted text gets a parent block named after the outline; a .md file is already a page
    // named after the outline, so its blocks start at the top level.
    var contents = ""
    var base = 0
    if !o.toFile {
      contents = "- \(outline.name)\n"
      base = 1
    }
    for n in notes {
      let indent = String(repeating: "\t", count: base + depth(of: n))
      var text = n.displayText
      if o.includeDate && n.transcript != nil {
        text += " [[\(Self.logseqDate(n.dateCreated))]]"
      }
      if o.linkAudio, let file = n.filePath {
        text += " ![audio](../assets/\(file))"
      }
      // Extra lines of a multi-line note stay inside the same block.
      text = text.replacingOccurrences(of: "\n", with: "\n" + indent + "  ")
      contents += indent + "- " + text + "\n"
    }
    return contents
  }

  private func markdownText(outline: Outline, options o: ExportOptions) -> String {
    var contents = "# \(outline.name) \n"
    for n in notes {
      var line = "- "
      if o.includeCheckboxes { line += n.isComplete ? "[x] " : "[ ] " }
      if o.linkAudio, let file = n.filePath {
        line += "[\(n.displayText)](./\(file))"
      } else {
        line += n.displayText
      }
      if o.includeDate && n.transcript != nil {
        line += " (\(Formatters.shortDateTime.string(from: n.dateCreated)))"
      }
      contents += String(repeating: " ", count: 4 * depth(of: n)) + line + "\n"
    }
    return contents
  }

  private func shareItems(contents: String, outline: Outline, options o: ExportOptions) -> ShareItems {
    guard o.toFile else { return ShareItems(items: [contents], subject: outline.name) }
    let safeName = outline.name.replacingOccurrences(of: "/", with: "-")
    let md = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeName).md")
    try? contents.write(to: md, atomically: true, encoding: .utf8)
    var items: [Any] = [md]
    if o.exportAudio {
      for file in notes.compactMap(\.filePath) {
        let url = db.recordingURL(file)
        if FileManager.default.fileExists(atPath: url.path) { items.append(url) }
      }
    }
    return ShareItems(items: items, subject: outline.name)
  }

  func shareItems(for note: Note) -> ShareItems {
    if let file = note.filePath {
      let url = db.recordingURL(file)
      return ShareItems(items: [note.displayText, url], subject: note.displayText)
    }
    return ShareItems(items: [note.displayText])
  }

  func mapsURL(for note: Note) -> URL? {
    guard let lat = note.latitude, let lng = note.longitude else { return nil }
    var c = URLComponents(string: "https://maps.apple.com/")!
    c.queryItems = [.init(name: "ll", value: "\(lat),\(lng)"), .init(name: "q", value: note.displayText)]
    return c.url
  }
}
