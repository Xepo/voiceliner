import SwiftUI
import UIKit

/// Turns off swipe-to-go-back while the host screen is visible: both the edge swipe and iOS 26's
/// swipe-anywhere content gesture, which fired whenever a row's indent drag missed. The back
/// button still works. Restored when the screen goes away so other screens keep it.
struct InteractivePopDisabler: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> Controller { Controller() }
  func updateUIViewController(_ controller: Controller, context: Context) {}

  final class Controller: UIViewController {
    private weak var nav: UINavigationController?

    override func viewDidLoad() {
      super.viewDidLoad()
      view.isHidden = true
      view.isUserInteractionEnabled = false
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      setEnabled(false)
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      setEnabled(false)  // navigationController may only resolve once fully in the hierarchy
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      setEnabled(true)
    }

    private func setEnabled(_ on: Bool) {
      if let found = navigationController { nav = found }
      guard let nav else { return }
      nav.interactivePopGestureRecognizer?.isEnabled = on
      if #available(iOS 26.0, *) {
        nav.interactiveContentPopGestureRecognizer?.isEnabled = on
      }
    }
  }
}
