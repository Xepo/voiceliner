import SwiftUI

/// Speaking an outline title. Records through the app's own mic path and transcribes with the
/// same on-device model as notes, in the transcription language from settings. The words show in
/// the field live while talking (once the model is loaded); the full-clip pass replaces them on
/// stop. The audio goes to a temp file that is deleted once transcribed: nothing becomes a note.
@MainActor
@Observable
final class TitleDictation {
  enum Phase: Equatable { case idle, listening, transcribing }

  private(set) var phase: Phase = .idle
  /// Shown under the field after a failed attempt; cleared by the next one.
  private(set) var problem: String?

  private var url: URL?
  private var onText: (@MainActor (String) -> Void)?
  private var heardLive = false
  private var liveTask: Task<Void, Never>?
  private var finishTask: Task<Void, Never>?

  var isBusy: Bool { phase != .idle }

  func start(app: AppModel, onText: @escaping @MainActor (String) -> Void) {
    guard phase == .idle, app.audio.state == .ready else { return }
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("title-\(UUID().uuidString.lowercased()).m4a")
    problem = nil
    Haptics.impact()
    let started = app.audio.startRecording(to: url) { [weak self] in
      guard let self, self.url == url else { return }
      self.discard()
      self.problem = "couldn't start the microphone"
    }
    guard started else { return }
    self.url = url
    self.onText = onText
    heardLive = false
    phase = .listening
    liveTask = app.audio.liveTranscription(locale: app.locale) { [weak self] text in
      guard let self, self.phase == .listening else { return }
      let title = Self.title(from: text)
      guard !title.isEmpty else { return }
      self.heardLive = true
      self.onText?(title)
    }
  }

  /// Stops listening and puts the full transcription in the field.
  func finish(app: AppModel) {
    guard phase == .listening, let url else { return }
    liveTask?.cancel()
    liveTask = nil
    if app.audio.isRecording { app.audio.stopRecording() }
    Haptics.impact()
    phase = .transcribing
    let locale = app.locale
    finishTask = Task { [weak self] in
      var text: String?
      var failed = false
      do {
        // Loads the model if needed (downloads it if it was never downloaded).
        text = try await ParakeetTranscriber.shared.transcribe(url: url, locale: locale)
      } catch {
        failed = true
      }
      try? FileManager.default.removeItem(at: url)
      guard let self, !Task.isCancelled else { return }
      let title = text.map(Self.title(from:)) ?? ""
      if !title.isEmpty {
        self.onText?(title)
      } else if !self.heardLive {
        // Keep a live result if there was one; otherwise say why nothing changed.
        self.problem = failed ? "couldn't transcribe, try again" : "didn't catch that"
      }
      self.reset()
    }
  }

  /// Drops whatever is in progress without touching the field (the sheet is going away).
  func cancel(app: AppModel) {
    switch phase {
    case .idle:
      return
    case .listening:
      liveTask?.cancel()
      if app.audio.isRecording { app.audio.stopRecording() }
      discard()
    case .transcribing:
      // The decode can't be interrupted; the task still deletes the file when it ends.
      finishTask?.cancel()
      reset()
    }
  }

  private func discard() {
    if let url { try? FileManager.default.removeItem(at: url) }
    reset()
  }

  private func reset() {
    liveTask?.cancel()
    liveTask = nil
    finishTask = nil
    url = nil
    onText = nil
    phase = .idle
  }

  /// Parakeet writes sentences; a title doesn't end in a period.
  nonisolated static func title(from transcript: String) -> String {
    var t = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    while let last = t.last, ".,;:…。".contains(last) { t.removeLast() }
    return t.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// Mic button beside the title field. Same gestures as the record bar: hold to talk and let go to
/// stop, or tap to talk hands-free and tap again to stop.
struct DictateTitleButton: View {
  @Binding var text: String
  let dictation: TitleDictation
  @Environment(AppModel.self) private var app
  @State private var pressStart: Date?

  private static let holdThreshold: TimeInterval = 0.5

  private var listening: Bool { dictation.phase == .listening }

  private var enabled: Bool {
    switch dictation.phase {
    case .listening: return true
    case .transcribing: return false
    case .idle: return app.audio.state == .ready || app.audio.state == .noPermission
    }
  }

  var body: some View {
    ZStack {
      Circle().fill(listening ? AnyShapeStyle(Color.warmRed.gradient)
                              : AnyShapeStyle(Color.classicPurple.opacity(0.18)))
      if dictation.phase == .transcribing {
        ProgressView().tint(.classicPurple)
      } else {
        Image(systemName: listening ? "stop.fill" : "mic.fill")
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(listening ? Color.white : Color.classicPurple)
      }
    }
    .frame(width: 38, height: 38)
    .shadow(color: listening ? Color.warmRed.opacity(0.45) : .clear, radius: 8, y: 2)
    .animation(.bouncy(duration: 0.15), value: dictation.phase)
    .contentShape(Circle())
    .overlay {
      PressSurface(handlers: .init(began: pressBegan, moved: { _ in }, ended: pressEnded))
    }
    .opacity(enabled ? 1 : 0.4)
    .allowsHitTesting(enabled)
    .accessibilityElement()
    .accessibilityLabel(listening ? "stop dictating title" : "dictate title")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { toggle() }
  }

  private func toggle() {
    switch dictation.phase {
    case .idle: begin()
    case .listening: dictation.finish(app: app)
    case .transcribing: break
    }
  }

  private func begin() {
    if app.audio.state == .noPermission {
      // First use before ever recording a note: ask, then start hands-free (the finger is long
      // gone by the time the prompt is answered).
      Task {
        await app.audio.requestPermission()
        if app.audio.state == .ready {
          dictation.start(app: app) { text = $0 }
        }
      }
      return
    }
    dictation.start(app: app) { text = $0 }
  }

  private func pressBegan(_ uptime: TimeInterval) {
    switch dictation.phase {
    case .idle:
      pressStart = app.audio.state == .ready ? Date() : nil
      begin()
    case .listening:
      // Stop on touch-down; the rest of this press does nothing.
      pressStart = nil
      dictation.finish(app: app)
    case .transcribing:
      pressStart = nil
    }
  }

  private func pressEnded(_ translation: CGSize, cancelled: Bool) {
    guard let start = pressStart else { return }
    pressStart = nil
    // A quick tap leaves it listening hands-free; letting go after a hold stops.
    if Date().timeIntervalSince(start) >= Self.holdThreshold { dictation.finish(app: app) }
  }
}

/// Status line under the title field while dictating.
struct TitleDictationStatus: View {
  let dictation: TitleDictation
  @State private var model = ModelStatus.shared

  var body: some View {
    Group {
      switch dictation.phase {
      case .listening:
        Text("listening...")
      case .transcribing:
        Text(model.waitingLabel ?? "transcribing...")
      case .idle:
        if let problem = dictation.problem { Text(problem) }
      }
    }
    .font(.work(.footnote))
    .foregroundStyle(Color.mutedText)
  }
}
