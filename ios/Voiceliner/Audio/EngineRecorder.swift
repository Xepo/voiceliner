import AVFoundation
import os

private let log = Logger(subsystem: "com.dv.voiceliner2", category: "recorder")

/// Long-lived mic capture on AVAudioEngine. Between recordings the engine is paused, not stopped:
/// the mic hardware is off, but the tap and prepared I/O unit stay, so the next start only has to
/// restart the hardware. Any audio that arrives between the engine starting and the file opening
/// is kept in a short pre-roll ring (at most `prerollSeconds`) and flushed into the file, so
/// nothing is lost. While recording it writes AAC (.m4a) to disk and keeps a 16 kHz mono Float
/// copy in memory for live transcription.
///
/// Threading: engine control (`startEngine`, `stopEngine`, `beginRecording`, `endRecording`)
/// runs only on `queue`, so the main thread never waits on audio hardware. `snapshot()`,
/// `duration` and `firstSampleUptime` are lock-protected and safe from anywhere. That confinement
/// is what makes the unchecked Sendable conformance hold; `onFirstBuffer` is set once at init.
final class EngineRecorder: @unchecked Sendable {
  static let asrSampleRate: Double = 16_000
  static let prerollSeconds: Double = 0.5

  private var engine = AVAudioEngine()
  private var tapFormat: AVAudioFormat?
  /// Input format of the file being written (queue-confined, like `tapFormat`).
  private var recordingFormat: AVAudioFormat?
  private let asrFormat = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: EngineRecorder.asrSampleRate, channels: 1, interleaved: false)!

  let queue: DispatchQueue

  /// Called (on the audio thread) with the capture time of the first sample after each engine
  /// start, on the systemUptime clock.
  var onFirstBuffer: ((TimeInterval) -> Void)?

  // Everything below is shared with the tap thread; guarded by `lock`.
  private let lock = NSLock()
  private var recording = false
  private var file: AVAudioFile?
  private var converter: AVAudioConverter?
  private var preroll: [AVAudioPCMBuffer] = []
  private var prerollFrames: AVAudioFrameCount = 0
  private var samples: [Float] = []
  private var framesWritten: AVAudioFramePosition = 0
  private var inputSampleRate: Double = 44_100
  private var firstBufferUptime: TimeInterval?
  private var configObserver: NSObjectProtocol?

  init(queue: DispatchQueue) {
    self.queue = queue
    observe(engine)
  }

  deinit {
    if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
  }

  /// Seconds of audio written so far.
  var duration: TimeInterval {
    lock.lock()
    defer { lock.unlock() }
    return inputSampleRate > 0 ? Double(framesWritten) / inputSampleRate : 0
  }

  /// Copy of the 16 kHz mono samples captured so far.
  func snapshot() -> [Float] {
    lock.lock()
    defer { lock.unlock() }
    return samples
  }

  /// How `startEngine()` got the mic going.
  enum StartPath { case alreadyRunning, resumed, cold }

  /// Starts the mic if it isn't running. The audio session must already be active.
  ///
  /// After `pauseEngine()` the engine keeps its tap and prepared I/O unit, so this only restarts
  /// the hardware (`.resumed`). The full install-prepare-start (`.cold`) runs the first time,
  /// after a route or configuration change, after `stopEngine()`, or if the input format moved.
  @discardableResult
  func startEngine() throws -> StartPath {
    if engine.isRunning, tapFormat != nil { return .alreadyRunning }
    let format = engine.inputNode.outputFormat(forBus: 0)
    if let tapFormat, tapFormat == format, format.sampleRate > 0 {
      resetCaptureState(sampleRate: format.sampleRate)
      do {
        try engine.start()
        return .resumed
      } catch {
        log.error("resume failed, starting cold: \(String(describing: error))")
      }
    }
    try startCold()
    return .cold
  }

  private func startCold() throws {
    teardownTap()
    engine.stop()
    var format = engine.inputNode.outputFormat(forBus: 0)
    if format.sampleRate <= 0 || format.channelCount == 0 {
      // Stale engine from a previous route; a fresh one picks up the current input.
      rebuildEngine()
      format = engine.inputNode.outputFormat(forBus: 0)
    }
    guard format.sampleRate > 0, format.channelCount > 0 else {
      throw NSError(domain: "EngineRecorder", code: 1, userInfo: [NSLocalizedDescriptionKey: "no input"])
    }
    resetCaptureState(sampleRate: format.sampleRate)
    tapFormat = format
    engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, when in
      self?.handle(buffer, at: when)
    }
    engine.prepare()
    do {
      try engine.start()
    } catch {
      teardownTap()
      throw error
    }
  }

  /// Restarts the mic from scratch while a recording stays open: for when a resumed engine
  /// reports running but delivers no audio. The file and samples so far are kept. Does nothing
  /// once the recording has ended, so it never turns the mic back on by itself.
  func restartCold() throws {
    lock.lock()
    let busy = recording
    lock.unlock()
    guard busy else { return }
    guard canResumeRecording(with: engine.inputNode.outputFormat(forBus: 0)) else {
      throw NSError(domain: "EngineRecorder", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "input format changed mid-recording"])
    }
    try startCold()
  }

  /// Whether audio in `format` can go into the file being written.
  private func canResumeRecording(with format: AVAudioFormat) -> Bool {
    guard let recordingFormat else { return true }
    return recordingFormat == format
  }

  private func resetCaptureState(sampleRate: Double) {
    lock.lock()
    inputSampleRate = sampleRate
    preroll.removeAll()
    prerollFrames = 0
    firstBufferUptime = nil
    lock.unlock()
  }

  /// Stops the mic hardware (the mic indicator goes off and nothing is captured) but keeps the
  /// tap and the prepared I/O unit, so the next `startEngine()` only has to restart the
  /// hardware. Only when not recording.
  func pauseEngine() {
    lock.lock()
    let busy = recording
    lock.unlock()
    guard !busy, engine.isRunning else { return }
    engine.pause()
  }

  /// Stops the mic and releases the prepared engine (only when not recording). The next start
  /// is a cold one.
  func stopEngine() {
    lock.lock()
    let busy = recording
    lock.unlock()
    guard !busy else { return }
    teardownTap()
    engine.stop()
  }

  /// Throws away the engine after media services reset; the old one can't be used again.
  func resetEngine() {
    lock.lock()
    let busy = recording
    lock.unlock()
    guard !busy else { return }
    rebuildEngine()
  }

  /// Begins writing to `url`, including whatever pre-roll the running engine has buffered.
  func beginRecording(to url: URL) throws {
    guard let format = tapFormat else {
      throw NSError(domain: "EngineRecorder", code: 2, userInfo: [NSLocalizedDescriptionKey: "engine not running"])
    }
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: format.sampleRate,
      AVNumberOfChannelsKey: format.channelCount,
      AVEncoderBitRateKey: 128_000,
    ]
    let newFile = try AVAudioFile(
      forWriting: url, settings: settings, commonFormat: format.commonFormat,
      interleaved: format.isInterleaved)
    let newConverter = AVAudioConverter(from: format, to: asrFormat)
    recordingFormat = format

    lock.lock()
    defer { lock.unlock() }
    file = newFile
    converter = newConverter
    samples.removeAll(keepingCapacity: true)
    samples.reserveCapacity(Int(Self.asrSampleRate) * 60)
    framesWritten = 0
    recording = true
    let buffered = preroll
    preroll.removeAll()
    prerollFrames = 0
    for b in buffered { writeLocked(b) }
  }

  /// Finalizes the file and returns the recorded duration. The engine keeps running; call
  /// `stopEngine()` to release the mic.
  func endRecording() -> TimeInterval {
    recordingFormat = nil
    lock.lock()
    recording = false
    file = nil  // closing the AVAudioFile finalizes the m4a
    converter = nil
    let d = inputSampleRate > 0 ? Double(framesWritten) / inputSampleRate : 0
    lock.unlock()
    return d
  }

  // MARK: Private

  /// When the first sample since the engine last started was captured (systemUptime clock), if
  /// it has arrived yet.
  var firstSampleUptime: TimeInterval? {
    lock.lock()
    defer { lock.unlock() }
    return firstBufferUptime
  }

  private func handle(_ buffer: AVAudioPCMBuffer, at when: AVAudioTime) {
    lock.lock()
    var first: TimeInterval?
    if firstBufferUptime == nil {
      // Host time and systemUptime are both mach_absolute_time based.
      let t = when.isHostTimeValid
        ? AVAudioTime.seconds(forHostTime: when.hostTime) : ProcessInfo.processInfo.systemUptime
      firstBufferUptime = t
      first = t
    }
    handleLocked(buffer)
    lock.unlock()
    if let first { onFirstBuffer?(first) }
  }

  private func handleLocked(_ buffer: AVAudioPCMBuffer) {
    if recording {
      writeLocked(buffer)
      return
    }
    // Not yet recording: keep a short ring of copies (the engine may reuse the tap's buffer).
    guard let copy = Self.copy(buffer) else { return }
    preroll.append(copy)
    prerollFrames += copy.frameLength
    let cap = AVAudioFrameCount(Self.prerollSeconds * inputSampleRate)
    while prerollFrames > cap, preroll.count > 1 {
      prerollFrames -= preroll.removeFirst().frameLength
    }
  }

  private func writeLocked(_ buffer: AVAudioPCMBuffer) {
    do {
      try file?.write(from: buffer)
    } catch {
      log.error("write failed: \(String(describing: error))")
    }
    framesWritten += AVAudioFramePosition(buffer.frameLength)
    if let converted = convert(buffer) { samples.append(contentsOf: converted) }
  }

  private func convert(_ buffer: AVAudioPCMBuffer) -> [Float]? {
    guard let converter else { return nil }
    let ratio = asrFormat.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
    guard let out = AVAudioPCMBuffer(pcmFormat: asrFormat, frameCapacity: capacity) else { return nil }
    var consumed = false
    var error: NSError?
    let status = converter.convert(to: out, error: &error) { _, inputStatus in
      if consumed {
        inputStatus.pointee = .noDataNow
        return nil
      }
      consumed = true
      inputStatus.pointee = .haveData
      return buffer
    }
    guard status != .error, let data = out.floatChannelData else { return nil }
    return Array(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
  }

  private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    guard let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
      return nil
    }
    out.frameLength = buffer.frameLength
    let src = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
    let dst = UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList)
    for (s, d) in zip(src, dst) {
      guard let sp = s.mData, let dp = d.mData else { continue }
      memcpy(dp, sp, Int(min(s.mDataByteSize, d.mDataByteSize)))
    }
    return out
  }

  private func teardownTap() {
    if tapFormat != nil { engine.inputNode.removeTap(onBus: 0) }
    tapFormat = nil
  }

  /// The engine stops itself on a configuration change (route, sample rate, media reset) and its
  /// I/O unit may no longer match the hardware. A recording in progress is restarted cold so it
  /// keeps capturing when the input format allows it; otherwise the next start is a cold one.
  private func configurationChanged() {
    if engine.isRunning, let tapFormat, tapFormat == engine.inputNode.outputFormat(forBus: 0) {
      return  // already restarted against the new configuration
    }
    lock.lock()
    let busy = recording
    lock.unlock()
    if busy, canResumeRecording(with: engine.inputNode.outputFormat(forBus: 0)) {
      // Same input format as the open file: pick the recording back up. (A different format,
      // e.g. a switch to a Bluetooth headset mic, can't go into the same file.)
      do {
        try startCold()
        log.info("restarted mic after configuration change")
      } catch {
        log.error("mic restart after configuration change failed: \(String(describing: error))")
      }
    } else {
      teardownTap()
      engine.stop()
    }
  }

  private func rebuildEngine() {
    teardownTap()
    engine.stop()
    if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    engine = AVAudioEngine()
    observe(engine)
  }

  private func observe(_ engine: AVAudioEngine) {
    configObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
    ) { [weak self] _ in
      guard let self else { return }
      log.info("engine configuration changed")
      self.queue.async { self.configurationChanged() }
    }
  }
}

/// Writes 16 kHz mono samples to a temporary WAV for the URL-based ASR API.
func writeTemporaryWav(_ samples: [Float]) throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString).wav")
  let format = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: EngineRecorder.asrSampleRate, channels: 1, interleaved: false)!
  let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                             interleaved: false)
  guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
  else { return url }
  buffer.frameLength = AVAudioFrameCount(samples.count)
  samples.withUnsafeBufferPointer { src in
    buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
  }
  try file.write(from: buffer)
  return url
}
