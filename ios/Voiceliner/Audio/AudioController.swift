import AVFoundation
import Observation
import os

private let log = Logger(subsystem: "com.dv.voiceliner2", category: "audio")

enum PlayerState: Equatable {
  case notLoaded, noPermission, notReady, error, ready, playing, recording, recordingContinuously
}

/// Owns the audio session, the recorder and the player. State lives on the main actor; anything
/// that touches audio hardware (session activation, engine start/stop, file open) runs on a
/// serial audio queue so the main thread never blocks on it.
///
/// Start latency, without an always-hot mic:
/// - the session category is set once at launch; each recording only activates it;
/// - right after launch a throwaway 200 ms recording primes the input unit, the AAC encoder and
///   the sample-rate converter (the Flutter app's "dummy recording");
/// - on touch-down the UI flips to "recording" immediately and the audio start is queued; the
///   recorder's pre-roll keeps everything from the moment the mic comes up;
/// - between recordings the engine is paused, not stopped: the mic hardware is off (no indicator,
///   nothing captured) but the tap and prepared I/O unit stay, so a press only has to restart the
///   hardware instead of rebuilding the input chain;
/// - the session is deactivated as soon as a recording ends, like the original.
@MainActor
@Observable
final class AudioController {
  private(set) var state: PlayerState = .notLoaded
  private let audioQueue = DispatchQueue(label: "com.dv.voiceliner2.audio", qos: .userInteractive)
  private let recorder: EngineRecorder
  private var player: AVAudioPlayer?
  private var playbackDelegate: PlaybackDelegate?
  private var configured = false
  private var primed = false
  private var primeTask: Task<Void, Never>?
  private var releaseTask: Task<Void, Never>?
  private var startGeneration = 0
  private var observers: [NSObjectProtocol] = []

  var isRecording: Bool { state == .recording || state == .recordingContinuously }

  /// How the last recording got going, measured from the finger touching the bar.
  struct StartTiming: Equatable {
    /// Touch-down until the app's handler ran (touch delivery).
    var toHandler: TimeInterval
    /// Touch-down until SwiftUI applied the "recording" state.
    var toRecordingShown: TimeInterval?
    /// Touch-down until the first captured mic sample.
    var toFirstSample: TimeInterval?
    /// Audio session activation and engine start, as measured on the audio queue.
    var session: TimeInterval?
    var engine: TimeInterval?
    var engineWasRunning = false
    /// The mic came back from a paused engine rather than a full (cold) start.
    var micResumed = false
  }
  private(set) var lastStart: StartTiming?
  private var touchUptime: TimeInterval?

  init() {
    recorder = EngineRecorder(queue: audioQueue)
    recorder.onFirstBuffer = { [weak self] uptime in
      Task { @MainActor in self?.firstBuffer(at: uptime) }
    }
    let nc = NotificationCenter.default
    observers.append(nc.addObserver(
      forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
    ) { [weak self] note in
      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      let began = raw == AVAudioSession.InterruptionType.began.rawValue
      MainActor.assumeIsolated { if began { self?.interruptionBegan() } }
    })
    observers.append(nc.addObserver(
      forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.mediaReset() }
    })
  }

  func load() {
    switch AVAudioApplication.shared.recordPermission {
    case .granted:
      configureSession()
    case .undetermined, .denied:
      state = .noPermission
    @unknown default:
      state = .noPermission
    }
  }

  func requestPermission() async {
    let granted = await AVAudioApplication.requestRecordPermission()
    if granted {
      ParakeetTranscriber.warmUp(onlyIfDownloaded: false)
      configureSession()
    } else {
      state = .noPermission
    }
  }

  private func configureSession() {
    state = .notReady
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(
        .playAndRecord, mode: .spokenAudio, options: [.allowBluetoothHFP, .defaultToSpeaker])
      configured = true
      state = .ready
      prime()
    } catch {
      log.error("session setup failed: \(String(describing: error))")
      state = .error
    }
  }

  /// The Flutter app's "dummy recording": record 200 ms to a temp file and throw it away.
  private func prime() {
    guard configured, !primed, state == .ready else { return }
    primed = true
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("prime.m4a")
    let rec = recorder
    audioQueue.async {
      do {
        try AVAudioSession.sharedInstance().setActive(true)
        try rec.startEngine()
        try rec.beginRecording(to: url)
      } catch {
        log.error("prime failed: \(String(describing: error))")
        _ = rec.endRecording()
      }
    }
    primeTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(200))
      guard let self, !Task.isCancelled else { return }
      self.finishPrime()
      try? FileManager.default.removeItem(at: url)
    }
  }

  private func finishPrime() {
    guard primeTask != nil else { return }
    primeTask = nil
    let rec = recorder
    audioQueue.async { _ = rec.endRecording() }
    if !isRecording { releaseSession(after: .zero) }
  }

  // MARK: Recording

  /// Flips to `.recording` right away and starts the mic on the audio queue. `onFailure` runs if
  /// the mic can't start (the caller should drop its pending note). Returns false only if a
  /// recording can't be attempted at all.
  @discardableResult
  func startRecording(to url: URL, touchUptime touch: TimeInterval? = nil,
                      onFailure: @escaping @MainActor () -> Void = {}) -> Bool {
    let handlerUptime = ProcessInfo.processInfo.systemUptime
    guard configured, !isRecording else { return false }
    stopPlaying(release: false)
    releaseTask?.cancel()
    releaseTask = nil
    let endPrime = primeTask != nil
    primeTask?.cancel()
    primeTask = nil

    startGeneration += 1
    let gen = startGeneration
    touchUptime = touch
    lastStart = touch.map { StartTiming(toHandler: handlerUptime - $0) }
    state = .recording

    let rec = recorder
    audioQueue.async { [weak self] in
      if endPrime { _ = rec.endRecording() }  // pressed during the launch warm-up
      let t0 = ProcessInfo.processInfo.systemUptime
      do {
        try AVAudioSession.sharedInstance().setActive(true)
        let t1 = ProcessInfo.processInfo.systemUptime
        let path = try rec.startEngine()
        let t2 = ProcessInfo.processInfo.systemUptime
        try rec.beginRecording(to: url)
        let firstSample = rec.firstSampleUptime
        Task { @MainActor in
          self?.startSucceeded(gen, session: t1 - t0, engine: t2 - t1, path: path, firstSample: firstSample)
        }
      } catch {
        log.error("record failed: \(String(describing: error))")
        _ = rec.endRecording()
        rec.stopEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        Task { @MainActor in self?.startFailed(gen, onFailure: onFailure) }
      }
    }
    return true
  }

  private func startSucceeded(_ gen: Int, session: TimeInterval, engine: TimeInterval,
                              path: EngineRecorder.StartPath, firstSample: TimeInterval?) {
    guard gen == startGeneration else { return }
    if path != .alreadyRunning { watchForSilentMic(gen) }
    guard var t = lastStart else { return }
    t.session = session
    t.engine = engine
    t.engineWasRunning = path == .alreadyRunning
    t.micResumed = path == .resumed
    if t.toFirstSample == nil {
      if path == .alreadyRunning {
        // Already capturing (warm-up still running): pre-roll covers the press.
        t.toFirstSample = 0
      } else if let firstSample, let touch = touchUptime {
        t.toFirstSample = max(firstSample - touch, 0)
      }
    }
    lastStart = t
    logStart()
  }

  /// A started engine that delivers no audio would record silence. If nothing has arrived half a
  /// second after the mic started, restart it from scratch once; the open file is kept.
  private func watchForSilentMic(_ gen: Int) {
    let rec = recorder
    Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(500))
      guard let self, gen == self.startGeneration, self.isRecording else { return }
      self.audioQueue.async {
        guard rec.firstSampleUptime == nil else { return }
        log.error("no mic audio 500ms after start; restarting the mic")
        do {
          try rec.restartCold()
        } catch {
          log.error("mic restart failed: \(String(describing: error))")
        }
      }
    }
  }

  private func startFailed(_ gen: Int, onFailure: @MainActor () -> Void) {
    guard gen == startGeneration, isRecording else { return }
    state = configured ? .ready : state
    Toaster.shared.show("Couldn't start recording")
    onFailure()
  }

  private func firstBuffer(at uptime: TimeInterval) {
    guard isRecording, let touch = touchUptime, var t = lastStart, t.toFirstSample == nil else { return }
    t.toFirstSample = max(uptime - touch, 0)
    lastStart = t
    logStart()
  }

  /// Called by the record bar once SwiftUI has applied the "recording" state.
  func markRecordingShown() {
    guard let touch = touchUptime, var t = lastStart, t.toRecordingShown == nil else { return }
    t.toRecordingShown = ProcessInfo.processInfo.systemUptime - touch
    lastStart = t
  }

  private func logStart() {
    guard let t = lastStart, t.toFirstSample != nil, t.engine != nil else { return }
    let ms = { (s: TimeInterval?) in s.map { "\(Int(($0 * 1000).rounded()))ms" } ?? "n/a" }
    let line = "touch→app \(ms(t.toHandler)), →shown \(ms(t.toRecordingShown)), "
      + "→mic \(ms(t.toFirstSample)); session \(ms(t.session)), engine \(ms(t.engine))"
      + (t.engineWasRunning ? " (engine was running)" : t.micResumed ? " (resumed)" : " (cold)")
    log.info("\(line, privacy: .public)")
  }

  /// 16 kHz mono samples of the recording in progress (empty when not recording).
  func liveSamples() -> [Float] { isRecording ? recorder.snapshot() : [] }

  func setContinuousRecording() {
    if state == .recording { state = .recordingContinuously }
  }

  /// Stops and returns the recorded duration. Waits for a start still in flight on the audio
  /// queue, so the file is always finalized.
  @discardableResult
  func stopRecording() -> TimeInterval {
    let rec = recorder
    let (duration, firstSample) = audioQueue.sync { () -> (TimeInterval, TimeInterval?) in
      let d = rec.endRecording()
      let first = rec.firstSampleUptime
      rec.pauseEngine()
      return (d, first)
    }
    if let firstSample { firstBuffer(at: firstSample) }
    if configured { state = .ready }
    releaseSession(after: .zero)
    return duration
  }

  // MARK: Playback

  func play(url: URL, onDone: @escaping @MainActor () -> Void) {
    guard !isRecording else { return }
    stopPlaying(release: false)
    releaseTask?.cancel()
    releaseTask = nil
    do {
      try audioQueue.sync { try AVAudioSession.sharedInstance().setActive(true) }
      let p = try AVAudioPlayer(contentsOf: url)
      let delegate = PlaybackDelegate { [weak self] in
        Task { @MainActor in
          guard let self else { return }
          self.player = nil
          if self.state == .playing { self.state = .ready }
          self.releaseSession(after: .zero)
          onDone()
        }
      }
      p.delegate = delegate
      playbackDelegate = delegate
      player = p
      state = .playing
      p.play()
    } catch {
      log.error("play failed: \(String(describing: error))")
      Toaster.shared.show("Couldn't play recording")
      onDone()
    }
  }

  func stopPlaying() { stopPlaying(release: true) }

  private func stopPlaying(release: Bool) {
    guard let player else { return }
    player.stop()
    self.player = nil
    playbackDelegate = nil
    if state == .playing { state = .ready }
    if release { releaseSession(after: .zero) }
  }

  // MARK: Session

  /// Deactivates the session (letting other apps' audio resume) unless something still needs it.
  private func releaseSession(after delay: Duration) {
    releaseTask?.cancel()
    releaseTask = Task { [weak self] in
      if delay > .zero { try? await Task.sleep(for: delay) }
      guard let self, !Task.isCancelled else { return }
      guard !self.isRecording, self.state != .playing, self.primeTask == nil else { return }
      let rec = self.recorder
      self.audioQueue.async {
        rec.pauseEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      }
    }
  }

  private func interruptionBegan() {
    if primeTask != nil { finishPrime() }
    let rec = recorder
    // A full stop: after an interruption the prepared I/O unit can't be trusted to resume.
    audioQueue.async { rec.stopEngine() }
  }

  private func mediaReset() {
    configured = false
    let rec = recorder
    audioQueue.async { rec.resetEngine() }
    configureSession()
  }
}

private final class PlaybackDelegate: NSObject, AVAudioPlayerDelegate {
  let onFinish: () -> Void
  init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { onFinish() }
  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) { onFinish() }
}
