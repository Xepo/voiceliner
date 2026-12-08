import AVFoundation
import Observation
import os

private let log = Logger(subsystem: "com.dv.voiceliner2", category: "audio")

enum PlayerState: Equatable {
  case notLoaded, noPermission, notReady, error, ready, playing, recording, recordingContinuously
}

/// Owns the audio session, the recorder and the player. Everything runs on the main actor.
///
/// Start latency, done the way the Flutter app did it (no always-hot mic):
/// - the session category is set once at launch; each recording only activates it;
/// - right after launch a throwaway 200 ms recording primes the input unit, the AAC encoder and
///   the sample-rate converter, so the first real press doesn't pay those one-time costs;
/// - the engine object is kept between recordings (not recreated), and capture starts on
///   touch-down; anything captured before the file opens is kept via the recorder's pre-roll;
/// - the session is deactivated as soon as a recording ends, like the original.
@MainActor
@Observable
final class AudioController {
  private(set) var state: PlayerState = .notLoaded
  private let recorder = EngineRecorder()
  private var player: AVAudioPlayer?
  private var playbackDelegate: PlaybackDelegate?
  private var configured = false
  private var primed = false
  private var primeTask: Task<Void, Never>?
  private var releaseTask: Task<Void, Never>?
  private var observers: [NSObjectProtocol] = []

  var isRecording: Bool { state == .recording || state == .recordingContinuously }

  /// How long the last recording took to get going, measured from the finger touching the bar.
  struct StartTiming: Equatable {
    /// Touch-down until the app's handler ran (touch delivery / gesture arbitration).
    var toHandler: TimeInterval
    /// Touch-down until startRecording returned and the UI switched to "recording".
    var toRecordingState: TimeInterval
    /// Touch-down until the first captured mic sample (nil if it hadn't arrived).
    var toFirstSample: TimeInterval?
    var engineWasRunning: Bool
  }
  private(set) var lastStart: StartTiming?
  private var pendingTouchUptime: TimeInterval?

  init() {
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
    let t0 = ContinuousClock.now
    do {
      try activateSession()
      try recorder.startEngine()
      try recorder.beginRecording(to: url)
      log.info("prime start took \(String(describing: ContinuousClock.now - t0), privacy: .public)")
    } catch {
      log.error("prime failed: \(String(describing: error))")
      _ = recorder.endRecording()
      recorder.stopEngine()
      releaseSession(after: .zero)
      return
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
    _ = recorder.endRecording()
    guard !isRecording else { return }
    recorder.stopEngine()
    releaseSession(after: .zero)
  }

  // MARK: Recording

  /// Starts recording to `url`. Returns false if the recorder couldn't start.
  @discardableResult
  func startRecording(to url: URL, touchUptime: TimeInterval? = nil) -> Bool {
    let handlerUptime = ProcessInfo.processInfo.systemUptime
    guard configured, !isRecording else { return false }
    if primeTask != nil {
      // Pressed during the launch warm-up: drop the throwaway file, reuse the running engine.
      primeTask?.cancel()
      primeTask = nil
      _ = recorder.endRecording()
    }
    stopPlaying(release: false)
    let t0 = ContinuousClock.now
    let wasRunning = recorder.isEngineRunning
    do {
      try activateSession()
      let t1 = ContinuousClock.now
      try recorder.startEngine()
      let t2 = ContinuousClock.now
      try recorder.beginRecording(to: url)
      state = .recording
      if let touchUptime {
        lastStart = StartTiming(
          toHandler: handlerUptime - touchUptime,
          toRecordingState: ProcessInfo.processInfo.systemUptime - touchUptime,
          toFirstSample: nil, engineWasRunning: wasRunning)
        pendingTouchUptime = touchUptime
        Task { [weak self] in
          try? await Task.sleep(for: .milliseconds(600))
          self?.fillFirstSample()
        }
      }
      let mode = wasRunning ? "running" : "cold"
      let timing = "session \(t1 - t0), engine \(t2 - t1), file \(ContinuousClock.now - t2)"
      log.info("record start (\(mode, privacy: .public)): \(timing, privacy: .public)")
      return true
    } catch {
      log.error("record failed: \(String(describing: error))")
      Toaster.shared.show("Couldn't start recording")
      _ = recorder.endRecording()
      recorder.stopEngine()
      releaseSession(after: .zero)
      return false
    }
  }

  private func fillFirstSample() {
    guard let touch = pendingTouchUptime, var t = lastStart else { return }
    pendingTouchUptime = nil
    // With the engine already running (pressed during the launch warm-up) the first sample
    // predates the touch; pre-roll covers it, so report zero.
    t.toFirstSample = recorder.firstSampleUptime.map { max($0 - touch, 0) }
    lastStart = t
    let ms = { (s: TimeInterval?) in s.map { "\(Int(($0 * 1000).rounded())) ms" } ?? "n/a" }
    let line = "touch→handler \(ms(t.toHandler)), touch→recording \(ms(t.toRecordingState)), "
      + "touch→first sample \(ms(t.toFirstSample))"
    log.info("\(line, privacy: .public)")
  }

  /// 16 kHz mono samples of the recording in progress (empty when not recording).
  func liveSamples() -> [Float] { isRecording ? recorder.snapshot() : [] }

  func setContinuousRecording() {
    if state == .recording { state = .recordingContinuously }
  }

  /// Stops and returns the recorded duration.
  @discardableResult
  func stopRecording() -> TimeInterval {
    let duration = recorder.endRecording()
    if configured { state = .ready }
    recorder.stopEngine()
    releaseSession(after: .zero)
    return duration
  }

  // MARK: Playback

  func play(url: URL, onDone: @escaping @MainActor () -> Void) {
    guard !isRecording else { return }
    stopPlaying(release: false)
    do {
      try activateSession()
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

  private func activateSession() throws {
    releaseTask?.cancel()
    releaseTask = nil
    try AVAudioSession.sharedInstance().setActive(true)
  }

  /// Deactivates the session (letting other apps' audio resume) unless something still needs it.
  private func releaseSession(after delay: Duration) {
    releaseTask?.cancel()
    releaseTask = Task { [weak self] in
      if delay > .zero { try? await Task.sleep(for: delay) }
      guard let self, !Task.isCancelled else { return }
      guard !self.isRecording, self.state != .playing, self.primeTask == nil else { return }
      self.recorder.stopEngine()
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
  }

  private func interruptionBegan() {
    if primeTask != nil { finishPrime() }
    recorder.stopEngine()
  }

  private func mediaReset() {
    configured = false
    configureSession()
  }
}

private final class PlaybackDelegate: NSObject, AVAudioPlayerDelegate {
  let onFinish: () -> Void
  init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { onFinish() }
  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) { onFinish() }
}
