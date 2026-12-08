import AVFoundation
import Observation
import os

private let log = Logger(subsystem: "com.dv.voiceliner2", category: "audio")

enum PlayerState: Equatable {
  case notLoaded, noPermission, notReady, error, ready, playing, recording, recordingContinuously
}

/// Owns the audio session, the recorder and the player. Everything runs on the main actor.
///
/// Start latency: activating a playAndRecord session and spinning up the input unit costs a few
/// hundred ms on device (more when AirPods have to switch to HFP). Two things hide that:
/// - "warm" mode (Settings > Recording): while the notes screen is open and the app is active, the
///   session stays active and the engine keeps running into a 0.5 s pre-roll ring, so pressing the
///   bar starts writing immediately, pre-roll included. Cost: the orange mic dot shows and other
///   audio (podcasts, music) pauses while that screen is up.
/// - otherwise the session lingers active for a while after each recording so quick follow-ups
///   skip activation; the mic itself is off (no orange dot).
@MainActor
@Observable
final class AudioController {
  private(set) var state: PlayerState = .notLoaded
  private let recorder = EngineRecorder()
  private var player: AVAudioPlayer?
  private var playbackDelegate: PlaybackDelegate?
  private var configured = false
  private var warm = false
  private var releaseTask: Task<Void, Never>?
  private var observers: [NSObjectProtocol] = []

  /// How long the session stays active after a recording when not warm.
  private static let linger: Duration = .seconds(20)

  var isRecording: Bool { state == .recording || state == .recordingContinuously }

  init() {
    recorder.onEngineStopped = { [weak self] in
      MainActor.assumeIsolated { self?.engineStopped() }
    }
    let nc = NotificationCenter.default
    observers.append(nc.addObserver(
      forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
    ) { [weak self] note in
      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      MainActor.assumeIsolated { self?.interrupted(ended: raw == AVAudioSession.InterruptionType.ended.rawValue) }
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
      if warm { warmUp() }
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
    } catch {
      log.error("session setup failed: \(String(describing: error))")
      state = .error
    }
  }

  // MARK: Warm mic

  /// Keep the mic hot (with pre-roll) while `on`. Driven by the notes screen + scene phase + the
  /// setting.
  func setWarm(_ on: Bool) {
    guard warm != on else { return }
    warm = on
    if on {
      warmUp()
    } else if !isRecording {
      recorder.stopEngine()
      if state != .playing { releaseSession(after: .zero) }
    }
  }

  private func warmUp() {
    guard warm, configured, state == .ready || state == .playing else { return }
    let t0 = ContinuousClock.now
    do {
      try activateSession()
      try recorder.startEngine()
      log.info("warm mic up in \(String(describing: ContinuousClock.now - t0), privacy: .public)")
    } catch {
      log.error("warm-up failed: \(String(describing: error))")
    }
  }

  // MARK: Recording

  /// Starts recording to `url`. Returns false if the recorder couldn't start.
  @discardableResult
  func startRecording(to url: URL) -> Bool {
    guard configured, !isRecording else { return false }
    stopPlaying(release: false)
    let t0 = ContinuousClock.now
    let wasHot = recorder.isEngineRunning
    do {
      try activateSession()
      let t1 = ContinuousClock.now
      try recorder.startEngine()
      let t2 = ContinuousClock.now
      try recorder.beginRecording(to: url)
      state = .recording
      let mode = wasHot ? "warm" : "cold"
      let timing = "session \(t1 - t0), engine \(t2 - t1), file \(ContinuousClock.now - t2)"
      log.info("record start (\(mode, privacy: .public)): \(timing, privacy: .public)")
      return true
    } catch {
      log.error("record failed: \(String(describing: error))")
      Toaster.shared.show("Couldn't start recording")
      _ = recorder.endRecording()
      if !warm { recorder.stopEngine() }
      releaseSession(after: .zero)
      return false
    }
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
    if warm {
      // A route change mid-recording may have stopped the engine; bring it back.
      warmUp()
    } else {
      recorder.stopEngine()
      releaseSession(after: Self.linger)
    }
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
      guard !self.warm, !self.isRecording, self.state != .playing else { return }
      self.recorder.stopEngine()
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
  }

  private func engineStopped() {
    // Route change (e.g. AirPods connected). If idle and warm, restart on the new route.
    if warm, !isRecording { warmUp() }
  }

  private func interrupted(ended: Bool) {
    if ended {
      if warm, !isRecording { warmUp() }
    } else {
      recorder.stopEngine()
    }
  }

  private func mediaReset() {
    configured = false
    configureSession()
    if warm, !isRecording { warmUp() }
  }
}

private final class PlaybackDelegate: NSObject, AVAudioPlayerDelegate {
  let onFinish: () -> Void
  init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { onFinish() }
  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) { onFinish() }
}
