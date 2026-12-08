import AVFoundation
import Observation
import os

private let log = Logger(subsystem: "com.dv.voiceliner", category: "audio")

enum PlayerState: Equatable {
  case notLoaded, noPermission, notReady, error, ready, playing, recording, recordingContinuously
}

/// Owns the audio session, the recorder and the player. Everything is synchronous on the main actor:
/// AVAudioRecorder.record() returns in a few ms once the session is active, so there's no warm-up
/// hack and no channel hop between tap-down and capture.
@MainActor
@Observable
final class AudioController {
  private(set) var state: PlayerState = .notLoaded
  private var recorder: AVAudioRecorder?
  private var player: AVAudioPlayer?
  private var playbackDelegate: PlaybackDelegate?
  private var configured = false

  var isRecording: Bool { state == .recording || state == .recordingContinuously }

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
    } catch {
      log.error("session setup failed: \(String(describing: error))")
      state = .error
    }
  }

  // MARK: Recording

  /// Starts recording to `url`. Returns false if the recorder couldn't start.
  @discardableResult
  func startRecording(to url: URL) -> Bool {
    guard configured, !isRecording else { return false }
    stopPlaying()
    do {
      try AVAudioSession.sharedInstance().setActive(true)
      let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: 44_100,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 128_000,
      ]
      let rec = try AVAudioRecorder(url: url, settings: settings)
      guard rec.record() else {
        log.error("recorder refused to start")
        return false
      }
      recorder = rec
      state = .recording
      return true
    } catch {
      log.error("record failed: \(String(describing: error))")
      Toaster.shared.show("Couldn't start recording")
      return false
    }
  }

  func setContinuousRecording() {
    if state == .recording { state = .recordingContinuously }
  }

  /// Stops and returns the recorded duration.
  @discardableResult
  func stopRecording() -> TimeInterval {
    let duration = recorder?.currentTime ?? 0
    recorder?.stop()
    recorder = nil
    state = configured ? .ready : state
    deactivateSession()
    return duration
  }

  // MARK: Playback

  func play(url: URL, onDone: @escaping @MainActor () -> Void) {
    guard !isRecording else { return }
    stopPlaying()
    do {
      try AVAudioSession.sharedInstance().setActive(true)
      let p = try AVAudioPlayer(contentsOf: url)
      let delegate = PlaybackDelegate { [weak self] in
        Task { @MainActor in
          guard let self else { return }
          self.player = nil
          if self.state == .playing { self.state = .ready }
          self.deactivateSession()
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

  func stopPlaying() {
    guard let player else { return }
    player.stop()
    self.player = nil
    playbackDelegate = nil
    if state == .playing { state = .ready }
    deactivateSession()
  }

  private func deactivateSession() {
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}

private final class PlaybackDelegate: NSObject, AVAudioPlayerDelegate {
  let onFinish: () -> Void
  init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { onFinish() }
  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) { onFinish() }
}
