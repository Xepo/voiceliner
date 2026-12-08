import FluidAudio
import Foundation

/// On-device ASR: NVIDIA Parakeet TDT 0.6B (v3 family) as Core ML on the Neural Engine, via FluidAudio.
///
/// The model (~600 MB) is downloaded from Hugging Face on first use and cached by FluidAudio in
/// Application Support. Loading is single-flight: concurrent transcribe calls share one download/compile.
actor ParakeetTranscriber {
  static let shared = ParakeetTranscriber()

  /// `.ultra` = moondream's post-training of parakeet-tdt-0.6b-v3: same 25 languages and speed as v3,
  /// lower WER (LibriSpeech other 3.81% vs 4.12%, FLEURS 11.7% vs 14.8%, per FluidAudio's benchmarks).
  /// Swap to `.v3` (stock NVIDIA weights) or `.phonon2` / `.bark3Clean` (English-only, iOS 18+) here.
  static let modelVersion: AsrModelVersion = .ultra

  private var manager: AsrManager?
  private var loading: Task<AsrManager, Error>?
  /// Tail of the serial job chain: the model only ever decodes one file at a time.
  private var tail: Task<Void, Never>?

  /// True once the model is loaded (live transcription only runs then; it never triggers a download).
  var isLoaded: Bool { manager != nil }

  var modelsOnDisk: Bool {
    AsrModels.modelsExist(
      at: AsrModels.defaultCacheDirectory(for: Self.modelVersion), version: Self.modelVersion)
  }

  func ready() async throws -> AsrManager {
    if let manager { return manager }
    if let loading { return try await loading.value }
    let alreadyDownloaded = modelsOnDisk
    let task = Task { () throws -> AsrManager in
      await ModelStatus.shared.begin(downloading: !alreadyDownloaded)
      let models = try await AsrModels.downloadAndLoad(version: Self.modelVersion)
      await ModelStatus.shared.set(.preparing)
      let asr = AsrManager(config: .default)
      try await asr.loadModels(models)
      return asr
    }
    loading = task
    do {
      let asr = try await task.value
      manager = asr
      loading = nil
      await ModelStatus.shared.set(.ready)
      return asr
    } catch {
      loading = nil
      await ModelStatus.shared.set(.failed(error.localizedDescription))
      throw error
    }
  }

  func transcribe(url: URL, locale: String) async throws -> String {
    let previous = tail
    let job = Task { () async throws -> String in
      await previous?.value
      return try await self.decode(url: url, locale: locale)
    }
    tail = Task { _ = try? await job.value }
    return try await job.value
  }

  /// Transcribes in-memory 16 kHz mono samples (the live preview while recording).
  func transcribe(samples: [Float], locale: String) async throws -> String {
    let url = try writeTemporaryWav(samples)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await transcribe(url: url, locale: locale)
  }

  private func decode(url: URL, locale: String) async throws -> String {
    let asr = try await ready()
    // The hint only constrains the decoder's script (Latin/Cyrillic/Greek); unknown codes fall back
    // to no hint.
    let code = locale.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
    var state = TdtDecoderState.make()
    let result = try await asr.transcribe(
      url, decoderState: &state, language: Language(rawValue: code.lowercased()))
    return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  struct LanguageOption: Hashable {
    let code: String
    let name: String
  }

  /// Languages the Parakeet v3 family covers (ISO 639-1 code + localized name), sorted by name.
  nonisolated static func languageOptions() -> [LanguageOption] {
    Language.allCases.map { lang in
      let code = String(describing: lang.rawValue)
      return LanguageOption(code: code, name: Locale.current.localizedString(forLanguageCode: code) ?? code)
    }
    .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
  }

  /// Starts the model download/compile in the background (no-op if already loaded).
  nonisolated static func warmUp(onlyIfDownloaded: Bool) {
    Task.detached(priority: .utility) {
      if onlyIfDownloaded, !(await shared.modelsOnDisk) { return }
      _ = try? await shared.ready()
    }
  }
}
