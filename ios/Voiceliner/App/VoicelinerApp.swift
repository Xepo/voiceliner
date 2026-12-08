import SwiftUI

@main
struct VoicelinerApp: App {
  @State private var app = AppModel()

  init() { Theme.applyAppearance() }

  var body: some Scene {
    WindowGroup {
      RootView()
        .environment(app)
        .tint(.classicPurple)
        .font(.work(.body))
    }
  }
}

struct RootView: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    @Bindable var app = app
    ZStack {
      if app.showSetup {
        NavigationStack {
          TranscriptionSetupView(isFirstRun: true) { app.finishSetup() }
        }
      } else {
        NavigationStack(path: $app.path) {
          OutlinesView()
            .navigationDestination(for: Route.self) { route in
              switch route {
              case let .notes(outlineId, scrollTo):
                NotesScreen(outlineId: outlineId, scrollTo: scrollTo)
              case .settings:
                SettingsView()
              case .timeline:
                TimelineScreen()
              case let .map(outlineId):
                NotesMapView(outlineId: outlineId)
              case .transcriptionLanguage:
                TranscriptionSetupView(isFirstRun: false, onContinue: nil)
              }
            }
        }
      }
      ToastOverlay()
    }
  }
}
