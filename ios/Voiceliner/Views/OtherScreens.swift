import MapKit
import SwiftUI

// MARK: - Settings

struct SettingsView: View {
  @Environment(AppModel.self) private var app
  @State private var locating = false

  private static func ms(_ s: TimeInterval?) -> String {
    s.map { "\(Int(($0 * 1000).rounded())) ms" } ?? "n/a"
  }

  var body: some View {
    @Bindable var app = app
    WarmForm {
      Section("Transcription") {
        Toggle(isOn: Binding(get: { app.shouldTranscribe }, set: { v in
          app.shouldTranscribe = v
          if v { ParakeetTranscriber.warmUp(onlyIfDownloaded: false) }
        })) {
          Label("Transcribe Recordings", systemImage: "waveform")
        }
        NavigationLink(value: Route.transcriptionLanguage) {
          Label {
            VStack(alignment: .leading) {
              Text("Transcription Language")
              Text("on-device Parakeet model").font(.work(.footnote)).foregroundStyle(Color.mutedText)
            }
          } icon: {
            Image(systemName: "globe")
          }
        }
        .disabled(!app.shouldTranscribe)
        if app.shouldTranscribe {
          LabeledContent {
            Text(modelStatusText).foregroundStyle(Color.mutedText)
          } label: {
            Label("Speech Model", systemImage: "cpu")
          }
        }
      }
      Section {
        Toggle(isOn: Binding(get: { app.shouldLocate }, set: { v in toggleLocation(v) })) {
          Label("Attach Location", systemImage: "mappin.and.ellipse")
        }
        .disabled(locating)
      } header: {
        Text("Location")
      } footer: {
        Text("remember where you took a note")
      }
      Section("Display") {
        Toggle(isOn: $app.showCompleted) {
          Label("Show Completed Notes", systemImage: "checkmark.circle")
        }
        Toggle(isOn: $app.showArchived) {
          Label("Show Archived Outlines", systemImage: "archivebox")
        }
        Toggle(isOn: Binding(get: { app.shouldTranscribe && app.allowRetranscription },
                             set: { app.allowRetranscription = $0 })) {
          Label("Re-transcription Option", systemImage: "arrow.clockwise")
        }
        .disabled(!app.shouldTranscribe)
      }
      if let t = app.audio.lastStart {
        Section {
          LabeledContent("Touch → app", value: Self.ms(t.toHandler))
          LabeledContent("Touch → recording shown", value: Self.ms(t.toRecordingShown))
          LabeledContent("Touch → mic live", value: Self.ms(t.toFirstSample))
          LabeledContent("Audio session on", value: Self.ms(t.session))
          LabeledContent("Mic start", value: t.engineWasRunning ? "already on"
                           : "\(Self.ms(t.engine)) (\(t.micResumed ? "warm" : "cold"))")
        } header: {
          Text("Last Recording Start")
        } footer: {
          Text("how long the last press took to start recording, measured from when your finger touched the bar. the screen and haptic react right away; the mic needs the audio session and mic start below before it hears anything.")
        }
      }
      Section("About") {
        Link(destination: URL(string: "https://github.com/Xepo/voiceliner")!) {
          Label("View Source Code", systemImage: "chevron.left.forwardslash.chevron.right")
        }
        LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
      }
    }
    .labelStyle(PurpleIconLabelStyle())
    .navigationTitle("Settings")
  }

  private var modelStatusText: String {
    switch ModelStatus.shared.phase {
    case .ready: return "ready"
    case let .downloading(f): return "downloading \(Int(f * 100))%"
    case .preparing: return "preparing"
    case .failed: return "failed"
    case .idle: return "not loaded"
    }
  }

  private func toggleLocation(_ enable: Bool) {
    guard enable else {
      app.shouldLocate = false
      return
    }
    locating = true
    Task {
      defer { locating = false }
      guard await LocationProvider.shared.requestAuthorization() else {
        Toaster.shared.show("Couldn't get location permission")
        return
      }
      guard await LocationProvider.shared.currentLocation() != nil else {
        Toaster.shared.show("Couldn't get location")
        return
      }
      app.shouldLocate = true
    }
  }
}

// MARK: - Transcription language

struct TranscriptionSetupView: View {
  let isFirstRun: Bool
  let onContinue: (() -> Void)?
  @Environment(AppModel.self) private var app
  private let options = ParakeetTranscriber.languageOptions()

  var body: some View {
    @Bindable var app = app
    WarmForm {
      Section {
        Picker("Language", selection: $app.locale) {
          ForEach(options, id: \.code) { opt in
            Text(opt.name).tag(opt.code)
          }
        }
        .pickerStyle(.navigationLink)
      } footer: {
        Text("Transcription runs entirely on your phone. The speech model (~600 MB) downloads in the background on first launch, so use Wi-Fi.")
      }
      if let onContinue {
        Section {
          Button("continue", action: onContinue)
            .frame(maxWidth: .infinity)
        }
      }
    }
    .navigationTitle(isFirstRun ? "Setup" : "Transcription Language")
    .onAppear {
      // Older values may be full locale ids ("en-US"); keep the language part if the model has it.
      let lang = app.locale.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() } ?? "en"
      let next = options.contains { $0.code == lang } ? lang : "en"
      if next != app.locale { app.locale = next }
    }
  }
}

// MARK: - Result note (search, timeline)

struct ResultNoteRow: View {
  let note: Note
  var truncate = true
  @Environment(AppModel.self) private var app
  @State private var playing = false

  var body: some View {
    HStack(spacing: 10) {
      if let file = note.filePath {
        Button {
          if playing {
            playing = false
            app.audio.stopPlaying()
          } else {
            playing = true
            app.audio.play(url: app.db.recordingURL(file)) { playing = false }
          }
        } label: {
          Image(systemName: playing ? "stop.circle" : "play.circle.fill")
            .font(.title2)
            .foregroundStyle(Color.classicPurple)
        }
        .buttonStyle(.borderless)
      } else {
        Image(systemName: "textformat").foregroundStyle(Color.classicPurple)
          .accessibilityLabel("text note")
      }
      Text(note.displayText)
        .lineLimit(truncate ? 1 : nil)
        .strikethrough(note.isComplete)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .background(note.isComplete ? Color.completedNote : noteColor(note.color).opacity(0.2),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    .contentShape(Rectangle())
    .onTapGesture { app.openOutline(note.outlineId, scrollTo: note.id) }
  }
}

// MARK: - Timeline

struct TimelineScreen: View {
  @Environment(AppModel.self) private var app
  @State private var notes: [Note]?

  var body: some View {
    Group {
      if let notes {
        if notes.isEmpty {
          Text("no notes yet!").font(.work(.title2)).foregroundStyle(Color.mutedText)
        } else {
          List(notes) { note in
            VStack(alignment: .leading, spacing: 5) {
              Text(Formatters.shortDateTime.string(from: note.dateCreated))
                .font(.work(.footnote, .medium))
                .foregroundStyle(Color.mutedText)
                .padding(.leading, 10)
              ResultNoteRow(note: note, truncate: true)
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
          }
          .listStyle(.plain)
          .warmListBackground()
          .defaultScrollAnchor(.bottom)
        }
      } else {
        Text("loading...").font(.work(.title2)).foregroundStyle(Color.mutedText)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.appBackground.ignoresSafeArea())
    .navigationTitle("Timeline")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink(value: Route.map(outlineId: nil)) { Image(systemName: "map") }
          .accessibilityLabel("map")
      }
    }
    .onAppear { notes = app.db.timeline() }
  }
}

// MARK: - Map

struct NotesMapView: View {
  let outlineId: String?
  @Environment(AppModel.self) private var app
  @State private var pins: [Note] = []
  @State private var loading = true
  @State private var position: MapCameraPosition = .automatic
  @State private var fitAll = true
  @State private var currentLocation: CLLocationCoordinate2D?

  var body: some View {
    Group {
      if loading {
        ProgressView()
      } else if !pins.isEmpty {
        Map(position: $position, interactionModes: [.pan, .zoom]) {
          ForEach(pins) { note in
            Annotation("", coordinate: CLLocationCoordinate2D(latitude: note.latitude!, longitude: note.longitude!)) {
              Button {
                app.openOutline(note.outlineId, scrollTo: note.id, replacingStack: true)
              } label: {
                Text(note.transcript ?? Formatters.shortDate.string(from: note.dateCreated))
                  .font(.work(.caption, .medium))
                  .lineLimit(1)
                  .frame(maxWidth: 130)
                  .padding(.horizontal, 10)
                  .padding(.vertical, 6)
                  .foregroundStyle(.white)
                  .background(Color.basePurple.opacity(0.75), in: Capsule())
              }
            }
          }
          if currentLocation != nil { UserAnnotation() }
        }
      } else if app.shouldLocate {
        Text("No notes have locations")
      } else {
        VStack(spacing: 12) {
          Text("Location attachment is off")
          Button("open settings") {
            app.path.removeLast()
            app.path.append(.settings)
          }
          .buttonStyle(.borderedProminent)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.appBackground.ignoresSafeArea())
    .navigationTitle("Map")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button(action: toggleFit) {
          Image(systemName: fitAll ? "location" : "map")
        }
        .accessibilityLabel(fitAll ? "go to current location" : "see all notes")
      }
    }
    .task { await load() }
  }

  private func load() async {
    pins = Array(app.db.locatedNotes(outlineId: outlineId).suffix(500))
    loading = false
    if app.shouldLocate, let loc = await LocationProvider.shared.currentLocation() {
      currentLocation = loc.coordinate
    }
  }

  private func toggleFit() {
    guard let currentLocation else {
      Toaster.shared.show("Location unavailable, enable it in settings")
      return
    }
    withAnimation {
      if fitAll {
        position = .region(MKCoordinateRegion(center: currentLocation, latitudinalMeters: 1500,
                                              longitudinalMeters: 1500))
      } else {
        position = .automatic
      }
    }
    fitAll.toggle()
  }
}
