import FluidAudio
import Flutter
import UIKit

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

  var modelsOnDisk: Bool {
    AsrModels.modelsExist(
      at: AsrModels.defaultCacheDirectory(for: Self.modelVersion), version: Self.modelVersion)
  }

  func ready() async throws -> AsrManager {
    if let manager { return manager }
    if let loading { return try await loading.value }
    let task = Task { () throws -> AsrManager in
      let models = try await AsrModels.downloadAndLoad(version: Self.modelVersion)
      let asr = AsrManager(config: .default)
      try await asr.loadModels(models)
      return asr
    }
    loading = task
    do {
      let asr = try await task.value
      manager = asr
      loading = nil
      return asr
    } catch {
      loading = nil
      throw error
    }
  }

  func transcribe(path: String, locale: String) async throws -> String {
    let asr = try await ready()
    // Locale arrives as "en" (new) or "en-US" (pre-Parakeet installs). The hint only constrains the
    // decoder's script (Latin/Cyrillic/Greek); unknown codes fall back to no hint.
    let code = locale.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
    var state = TdtDecoderState.make()
    let result = try await asr.transcribe(
      URL(fileURLWithPath: path), decoderState: &state, language: Language(rawValue: code.lowercased()))
    return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

@UIApplicationMain
@objc class AppDelegate: FlutterAppDelegate {
  private func receiveTxRequest(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
      result(FlutterError(code: "FAILED_REC", message: "missing path", details: nil))
      return
    }
    let locale = args["locale"] as? String ?? "en"
    Task {
      do {
        let text = try await ParakeetTranscriber.shared.transcribe(path: path, locale: locale)
        DispatchQueue.main.async { result(text) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "FAILED_REC", message: "\(error)", details: nil))
        }
      }
    }
  }

  /// No OS permission is needed for on-device inference. Kept for the channel contract: starts the model
  /// download/compile in the background and returns true immediately; transcribe awaits the same load.
  private func requestTxPermission(result: @escaping FlutterResult) {
    Task.detached(priority: .utility) { _ = try? await ParakeetTranscriber.shared.ready() }
    result(true)
  }

  /// Languages the Parakeet v3 family covers, keyed by ISO 639-1 code: {"en": "English", ...}.
  private func getLocaleOptions(result: @escaping FlutterResult) {
    var localeOptions: [String: String] = [:]
    for lang in Language.allCases {
      localeOptions[lang.rawValue] =
        Locale.current.localizedString(forLanguageCode: lang.rawValue) ?? lang.rawValue
    }
    result(localeOptions)
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let controller: FlutterViewController = window?.rootViewController as! FlutterViewController
    let transcribeChannel = FlutterMethodChannel(
      name: "voiceoutliner.saga.chat/iostx", binaryMessenger: controller.binaryMessenger)
    transcribeChannel.setMethodCallHandler({
      (call: FlutterMethodCall, result: @escaping FlutterResult) -> Void in
      switch call.method {
      case "transcribe":
        self.receiveTxRequest(call: call, result: result)
      case "requestPermission":
        self.requestTxPermission(result: result)
      case "getLocaleOptions":
        self.getLocaleOptions(result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    })
    // Warm the model (Core ML compile/load, ~3 s cold) only if it is already downloaded, so a fresh
    // install never pulls ~600 MB before the user opts into transcription.
    Task.detached(priority: .utility) {
      if await ParakeetTranscriber.shared.modelsOnDisk {
        _ = try? await ParakeetTranscriber.shared.ready()
      }
    }
    GeneratedPluginRegistrant.register(with: self)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
