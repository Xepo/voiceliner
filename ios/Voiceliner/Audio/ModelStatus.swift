import FluidAudio
import Foundation
import Observation

/// Observable state of the Parakeet model download/compile, for the progress banner and the
/// "waiting for speech model" note placeholder.
///
/// FluidAudio's downloader doesn't report progress, so download progress is estimated from bytes on
/// disk (the model cache plus in-flight URLSession files in tmp/) against the model's ~600 MB size.
@MainActor
@Observable
final class ModelStatus {
  static let shared = ModelStatus()

  enum Phase: Equatable {
    case idle
    case downloading(Double)
    case preparing
    case ready
    case failed(String)
  }

  private(set) var phase: Phase = .idle
  private var monitor: Task<Void, Never>?

  private static let expectedBytes: Double = 600_000_000

  var isReady: Bool { phase == .ready }

  /// Short status for placeholders, nil when ready or idle.
  var waitingLabel: String? {
    switch phase {
    case let .downloading(f): return "downloading speech model (\(Int(f * 100))%)..."
    case .preparing: return "preparing speech model..."
    case .failed: return "speech model unavailable, will retry"
    default: return nil
    }
  }

  func begin(downloading: Bool) {
    if downloading {
      if case .downloading = phase { return }
      phase = .downloading(0)
      startMonitor()
    } else if phase != .ready {
      phase = .preparing
    }
  }

  func set(_ new: Phase) {
    phase = new
    if case .downloading = new { return }
    monitor?.cancel()
    monitor = nil
  }

  private func startMonitor() {
    monitor?.cancel()
    let cacheDir = AsrModels.defaultCacheDirectory(for: ParakeetTranscriber.modelVersion)
    let baseline = Self.directorySize(cacheDir) + Self.directorySize(FileManager.default.temporaryDirectory)
    monitor = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(500))
        let bytes = await Task.detached(priority: .utility) {
          Self.directorySize(cacheDir) + Self.directorySize(FileManager.default.temporaryDirectory)
        }.value
        guard let self, !Task.isCancelled, case .downloading = self.phase else { return }
        let fraction = min(max(Double(bytes - baseline) / Self.expectedBytes, 0), 0.99)
        if fraction >= 0.99 {
          self.phase = .preparing
          return
        }
        self.phase = .downloading(fraction)
      }
    }
  }

  nonisolated static func directorySize(_ url: URL) -> Int64 {
    guard let e = FileManager.default.enumerator(
      at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey], options: [])
    else { return 0 }
    var total: Int64 = 0
    for case let file as URL in e {
      let v = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
      total += Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
    }
    return total
  }
}
