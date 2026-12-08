import SwiftUI
import UIKit

/// UIKit text field: focuses itself when shown and can select its contents, which SwiftUI's
/// TextField can't do reliably inside a freshly presented sheet.
struct FocusTextField: UIViewRepresentable {
  @Binding var text: String
  var placeholder: String
  var capitalization: UITextAutocapitalizationType = .sentences
  var autofocus = true
  var selectAll = false
  var onSubmit: () -> Void = {}

  func makeUIView(context: Context) -> AutoFocusTextField {
    let tf = AutoFocusTextField()
    tf.placeholder = placeholder
    tf.text = text
    tf.font = .preferredFont(forTextStyle: .body)
    tf.adjustsFontForContentSizeCategory = true
    tf.autocapitalizationType = capitalization
    tf.autocorrectionType = .yes
    tf.clearButtonMode = .whileEditing
    tf.returnKeyType = .done
    tf.delegate = context.coordinator
    tf.autofocus = autofocus
    tf.selectAllOnFocus = selectAll
    tf.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
    tf.setContentHuggingPriority(.defaultLow, for: .horizontal)
    tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return tf
  }

  func updateUIView(_ tf: AutoFocusTextField, context: Context) {
    if tf.text != text { tf.text = text }
    context.coordinator.parent = self
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  final class Coordinator: NSObject, UITextFieldDelegate {
    var parent: FocusTextField
    init(_ parent: FocusTextField) { self.parent = parent }
    @objc func changed(_ tf: UITextField) { parent.text = tf.text ?? "" }
    func textFieldShouldReturn(_ tf: UITextField) -> Bool {
      parent.onSubmit()
      return false
    }
  }
}

final class AutoFocusTextField: UITextField {
  var autofocus = false
  var selectAllOnFocus = false
  private var focusedOnce = false

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil, autofocus, !focusedOnce else { return }
    focusedOnce = true
    DispatchQueue.main.async { [weak self] in
      guard let self, self.becomeFirstResponder(), self.selectAllOnFocus else { return }
      DispatchQueue.main.async { self.selectAll(nil) }
    }
  }
}

/// Multi-line UIKit text view (full system editing: dictation, Writing Tools, etc.) that focuses
/// itself and selects everything, so a transcript can be replaced by just typing.
struct FocusTextView: UIViewRepresentable {
  @Binding var text: String
  var selectAll = true

  func makeUIView(context: Context) -> AutoFocusTextView {
    let tv = AutoFocusTextView()
    tv.text = text
    tv.font = .preferredFont(forTextStyle: .body)
    tv.adjustsFontForContentSizeCategory = true
    tv.autocapitalizationType = .sentences
    tv.backgroundColor = .clear
    tv.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
    tv.delegate = context.coordinator
    tv.selectAllOnFocus = selectAll
    return tv
  }

  func updateUIView(_ tv: AutoFocusTextView, context: Context) {
    if tv.text != text { tv.text = text }
    context.coordinator.parent = self
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  final class Coordinator: NSObject, UITextViewDelegate {
    var parent: FocusTextView
    init(_ parent: FocusTextView) { self.parent = parent }
    func textViewDidChange(_ tv: UITextView) { parent.text = tv.text }
  }
}

final class AutoFocusTextView: UITextView {
  var selectAllOnFocus = true
  private var focusedOnce = false

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil, !focusedOnce else { return }
    focusedOnce = true
    DispatchQueue.main.async { [weak self] in
      guard let self, self.becomeFirstResponder(), self.selectAllOnFocus, !self.text.isEmpty else { return }
      DispatchQueue.main.async { self.selectAll(nil) }
    }
  }
}

/// A one-character field that opens straight to the emoji keyboard.
struct EmojiField: UIViewRepresentable {
  @Binding var emoji: String

  func makeUIView(context: Context) -> EmojiTextField {
    let tf = EmojiTextField()
    tf.text = emoji
    tf.font = .systemFont(ofSize: 44)
    tf.textAlignment = .center
    tf.tintColor = .clear
    tf.delegate = context.coordinator
    tf.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
    return tf
  }

  func updateUIView(_ tf: EmojiTextField, context: Context) {
    if tf.text != emoji { tf.text = emoji }
    context.coordinator.parent = self
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  final class Coordinator: NSObject, UITextFieldDelegate {
    var parent: EmojiField
    init(_ parent: EmojiField) { self.parent = parent }

    // Select the current emoji so the next one typed replaces it.
    func textFieldDidBeginEditing(_ tf: UITextField) {
      DispatchQueue.main.async { tf.selectAll(nil) }
    }

    @objc func changed(_ tf: UITextField) {
      guard let last = (tf.text ?? "").last else {
        tf.text = parent.emoji
        return
      }
      let picked = String(last)
      tf.text = picked
      parent.emoji = picked
      tf.resignFirstResponder()
    }

    func textFieldShouldReturn(_ tf: UITextField) -> Bool {
      tf.resignFirstResponder()
      return false
    }
  }
}

final class EmojiTextField: UITextField {
  override var textInputMode: UITextInputMode? {
    UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
  }

  override var textInputContextIdentifier: String? { "" }
}
