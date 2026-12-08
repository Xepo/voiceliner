import AVFoundation
import os

private let log = Logger(subsystem: "com.dv.voiceliner2", category: "recorder")

/// Long-lived mic capture on AVAudioEngine (the engine object is reused between recordings). Any
/// audio that arrives between the engine starting and the file opening is kept in a short
/// pre-roll ring (at most `prerollSeconds`) and flushed into the file, so nothing is lost. While
/// recording it writes AAC (.m4a) to disk and keeps a 16 kHz mono Float copy in memory for live
/// transcription.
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

  var isEngineRunning: Bool { engine.isRunning }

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

  /// Starts the mic if it isn't running. The audio session must already be active. No-op when
  /// already running.
  func startEngine() throws {
    if engine.isRunning, tapFormat != nil { return }
    teardownTap()
    var format = engine.inputNode.outputFormat(forBus: 0)
    if format.sampleRate <= 0 || format.channelCount == 0 {
      // Stale engine from a previous route; a fresh one picks up the current input.
      rebuildEngine()
      format = engine.inputNode.outputFormat(forBus: 0)
    }
    guard format.sampleRate > 0, format.channelCount > 0 else {
      throw NSError(domain: "EngineRecorder", code: 1, userInfo: [NSLocalizedDescriptionKey: "no input"])
    }
    lock.lock()
    inputSampleRate = format.sampleRate
    preroll.removeAll()
    prerollFrames = 0
    firstBufferUptime = nil
    lock.unlock()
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

  /// Stops the mic (only when not recording).
  func stopEngine() {
    lock.lock()
    let busy = recording
    lock.unlock()
    guard !busy else { return }
    teardownTap()
    engine.stop()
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
      // The engine has stopped; the tap's format may no longer match the hardware.
      self.queue.async { self.teardownTap() }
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
