import CoreLocation

/// One-shot location fixes for tagging notes.
@MainActor
final class LocationProvider: NSObject, CLLocationManagerDelegate {
  static let shared = LocationProvider()

  private let manager = CLLocationManager()
  private var locationWaiters: [CheckedContinuation<CLLocation?, Never>] = []
  private var authWaiters: [CheckedContinuation<Bool, Never>] = []

  override init() {
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
  }

  private var isAuthorized: Bool {
    let s = manager.authorizationStatus
    return s == .authorizedWhenInUse || s == .authorizedAlways
  }

  /// Asks for when-in-use permission if needed. Returns whether location is usable.
  func requestAuthorization() async -> Bool {
    switch manager.authorizationStatus {
    case .authorizedAlways, .authorizedWhenInUse: return true
    case .denied, .restricted: return false
    default:
      return await withCheckedContinuation { cont in
        authWaiters.append(cont)
        manager.requestWhenInUseAuthorization()
      }
    }
  }

  /// A fix with accuracy under 1 km, or nil.
  func currentLocation() async -> CLLocation? {
    guard await requestAuthorization() else { return nil }
    let loc: CLLocation? = await withCheckedContinuation { cont in
      locationWaiters.append(cont)
      if locationWaiters.count == 1 { manager.requestLocation() }
    }
    guard let loc, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy < 1000 else { return nil }
    return loc
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    let loc = locations.last
    Task { @MainActor in self.finishLocation(loc) }
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    Task { @MainActor in self.finishLocation(nil) }
  }

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    Task { @MainActor in
      let status = self.manager.authorizationStatus
      guard status != .notDetermined else { return }
      let waiters = self.authWaiters
      self.authWaiters = []
      waiters.forEach { $0.resume(returning: self.isAuthorized) }
    }
  }

  private func finishLocation(_ loc: CLLocation?) {
    let waiters = locationWaiters
    locationWaiters = []
    waiters.forEach { $0.resume(returning: loc) }
  }
}
