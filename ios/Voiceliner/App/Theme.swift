import SwiftUI
import UIKit

// Warm look carried over from the Flutter app: Work Sans, lavender/plum surfaces, purple accents.

enum WorkSans: String {
  case regular = "WorkSans-Regular"
  case medium = "WorkSans-Medium"
  case semibold = "WorkSans-SemiBold"
}

extension Font.TextStyle {
  var baseSize: CGFloat {
    switch self {
    case .largeTitle: return 34
    case .title: return 28
    case .title2: return 22
    case .title3: return 20
    case .headline, .body: return 17
    case .callout: return 16
    case .subheadline: return 15
    case .footnote: return 13
    case .caption: return 12
    case .caption2: return 11
    default: return 17
    }
  }
}

extension Font {
  /// Work Sans at a Dynamic Type style's size (scales with the user's text size).
  static func work(_ style: Font.TextStyle, _ weight: WorkSans = .regular) -> Font {
    .custom(weight.rawValue, size: style.baseSize, relativeTo: style)
  }

  static func work(size: CGFloat, _ weight: WorkSans = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
    .custom(weight.rawValue, size: size, relativeTo: style)
  }
}

extension UIFont {
  static func work(_ weight: WorkSans, size: CGFloat, style: UIFont.TextStyle = .body) -> UIFont {
    let base = UIFont(name: weight.rawValue, size: size) ?? .systemFont(ofSize: size)
    return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
  }
}

extension UIColor {
  convenience init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1) {
    self.init(red: r / 255, green: g / 255, blue: b / 255, alpha: a)
  }

  static func dynamic(light: UIColor, dark: UIColor) -> UIColor {
    UIColor { $0.userInterfaceStyle == .dark ? dark : light }
  }
}

extension Color {
  /// Screen background: soft lavender by day, deep plum at night.
  static let appBackground = Color(uiColor: .dynamic(
    light: UIColor(r: 246, g: 243, b: 251), dark: UIColor(r: 21, g: 17, b: 29)))
  /// Raised surfaces (outline cards, form rows).
  static let cardBackground = Color(uiColor: .dynamic(
    light: .white, dark: UIColor(r: 37, g: 31, b: 49)))
  /// Purple-tinted secondary text.
  static let mutedText = Color(uiColor: .dynamic(
    light: UIColor(r: 122, g: 110, b: 140), dark: UIColor(r: 168, g: 156, b: 188)))
  static let cardShadow = Color(r: 120, g: 80, b: 200, a: 0.10)
}

@MainActor
enum Theme {
  /// UIKit appearance for what SwiftUI doesn't style directly (nav bar titles, search field).
  static func applyAppearance() {
    let titleColor = UIColor.label
    let title: [NSAttributedString.Key: Any] = [
      .font: UIFont.work(.semibold, size: 18, style: .headline), .foregroundColor: titleColor,
    ]
    let large: [NSAttributedString.Key: Any] = [
      .font: UIFont.work(.semibold, size: 34, style: .largeTitle), .foregroundColor: titleColor,
    ]

    let scrollEdge = UINavigationBarAppearance()
    scrollEdge.configureWithTransparentBackground()
    scrollEdge.titleTextAttributes = title
    scrollEdge.largeTitleTextAttributes = large

    let standard = UINavigationBarAppearance()
    standard.configureWithDefaultBackground()
    standard.titleTextAttributes = title
    standard.largeTitleTextAttributes = large

    let bar = UINavigationBar.appearance()
    bar.standardAppearance = standard
    bar.compactAppearance = standard
    bar.scrollEdgeAppearance = scrollEdge

    UITextField.appearance(whenContainedInInstancesOf: [UISearchBar.self]).font =
      .work(.regular, size: 17)
    UISwitch.appearance().onTintColor = UIColor(r: 169, g: 129, b: 234)
  }
}

/// White/plum rounded card with a faint purple shadow.
struct CardBackground: ViewModifier {
  var radius: CGFloat = 18

  func body(content: Content) -> some View {
    content
      .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
      .shadow(color: .cardShadow, radius: 8, y: 3)
  }
}

extension View {
  func card(radius: CGFloat = 18) -> some View { modifier(CardBackground(radius: radius)) }

  /// Lavender screen background behind a List/Form.
  func warmListBackground() -> some View {
    scrollContentBackground(.hidden).background(Color.appBackground.ignoresSafeArea())
  }
}

/// Settings-style icon: white SF Symbol on a purple rounded square.
struct PurpleIconLabelStyle: LabelStyle {
  var color: Color = .classicPurple

  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 12) {
      configuration.icon
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: 29, height: 29)
        .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      configuration.title
    }
  }
}

/// Form with lavender background and card-colored rows.
struct WarmForm<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    Form {
      Group { content }.listRowBackground(Color.cardBackground)
    }
    .warmListBackground()
  }
}
