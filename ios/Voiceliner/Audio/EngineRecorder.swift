import AVFoundation
import os

private let log = Logger(subsystem: "com.dv.voiceliner2", category: "recorder")

/// Records the mic with AVAudioEngine: writes AAC (.m4a) to disk and, at the same time, keeps a
/// 16 kHz mono Float copy in memory so the in-progress audio can be transcribed live.
final class EngineRecorder {
  static let asrSampleRate: Double = 16_000

  private let engine = AVAudioEngine()
  private var file: AVAudioFile?
  private var converter: AVAudioConverter?
  private let asrFormat = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: EngineRecorder.asrSampleRate, channels: 1, interleaved: false)!

  private let lock = NSLock()
  private var samples: [Float] = []
  private var framesWritten: AVAudioFramePosition = 0
  private var inputSampleRate: Double = 44_100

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

  func start(writingTo url: URL) throws {
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      throw NSError(domain: "EngineRecorder", code: 1, userInfo: [NSLocalizedDescriptionKey: "no input"])
    }
    inputSampleRate = format.sampleRate
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: format.sampleRate,
      AVNumberOfChannelsKey: format.channelCount,
      AVEncoderBitRateKey: 128_000,
    ]
    let file = try AVAudioFile(
      forWriting: url, settings: settings, commonFormat: format.commonFormat,
      interleaved: format.isInterleaved)
    self.file = file
    converter = AVAudioConverter(from: format, to: asrFormat)
    samples.removeAll(keepingCapacity: true)
    samples.reserveCapacity(Int(Self.asrSampleRate) * 60)
    framesWritten = 0

    input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
      self?.handle(buffer)
    }
    engine.prepare()
    try engine.start()
  }

  private func handle(_ buffer: AVAudioPCMBuffer) {
    do {
      try file?.write(from: buffer)
    } catch {
      log.error("write failed: \(String(describing: error))")
    }
    let converted = convert(buffer)
    lock.lock()
    framesWritten += AVAudioFramePosition(buffer.frameLength)
    if let converted { samples.append(contentsOf: converted) }
    lock.unlock()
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

  /// Stops capture and finalizes the file. Returns the recorded duration.
  func stop() -> TimeInterval {
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    let d = duration
    file = nil  // closing the AVAudioFile finalizes the m4a
    converter = nil
    return d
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
