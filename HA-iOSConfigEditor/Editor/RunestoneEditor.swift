import Runestone
import SwiftUI
import UIKit

/// Gives SwiftUI code access to the live `TextView` (reading the text on save, undo/redo) without pushing every
/// keystroke through a `Binding<String>`.
final class EditorController {
    fileprivate(set) weak var textView: TextView?

    var text: String { textView?.text ?? "" }
}

/// A file's text with its syntax-highlighting state already built.
struct EditorDocument: @unchecked Sendable {
    // `TextViewState` isn't Sendable, but it's handed over once from the background task that built it and is
    // only used on the main actor afterwards.
    let state: TextViewState
    let language: LanguageCatalog.Entry?

    /// Builds the Runestone state, including the full Tree-sitter parse, off the main thread so opening a
    /// multi-megabyte file (e.g. `.storage/core.entity_registry`) doesn't freeze the UI.
    static func prepare(text: String, fileName: String) async -> EditorDocument {
        await Task.detached(priority: .userInitiated) {
            let language = LanguageCatalog.entry(forFileName: fileName, contents: text)
            let state = if let language {
                TextViewState(text: text, language: language.language(), languageProvider: CatalogLanguageProvider())
            } else {
                TextViewState(text: text)
            }
            return EditorDocument(state: state, language: language)
        }.value
    }
}

/// SwiftUI wrapper around Runestone's `TextView`.
///
/// The document arrives as a prepared `TextViewState` (see ``EditorDocument/prepare(text:fileName:)``) so the
/// Tree-sitter parse happens off the main thread. Runestone owns the text from then on; read it back via
/// ``EditorController``.
struct RunestoneEditor: UIViewRepresentable {
    let state: TextViewState
    let controller: EditorController
    var lineWrapping = true
    var onChange: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange)
    }

    func makeUIView(context: Context) -> TextView {
        let textView = TextView()
        textView.backgroundColor = .systemBackground
        textView.editorDelegate = context.coordinator
        textView.showLineNumbers = true
        textView.lineSelectionDisplayType = .line
        textView.isLineWrappingEnabled = lineWrapping
        textView.isFindInteractionEnabled = true
        textView.indentStrategy = .space(length: 2)
        textView.characterPairs = Pair.defaults
        textView.gutterLeadingPadding = 8
        textView.verticalOverscrollFactor = 0.5
        textView.alwaysBounceVertical = true
        textView.contentInsetAdjustmentBehavior = .always
        // Config files are code: never let the keyboard "fix" them.
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.spellCheckingType = .no
        textView.inputAccessoryView = KeyboardAccessory(textView: textView)

        textView.setState(state)

        controller.textView = textView
        return textView
    }

    func updateUIView(_ textView: TextView, context: Context) {
        context.coordinator.onChange = onChange
        if textView.isLineWrappingEnabled != lineWrapping {
            textView.isLineWrappingEnabled = lineWrapping
        }
    }

    final class Coordinator: NSObject, TextViewDelegate {
        var onChange: () -> Void

        init(onChange: @escaping () -> Void) {
            self.onChange = onChange
        }

        func textViewDidChange(_ textView: TextView) {
            onChange()
        }
    }

    /// Auto-closing brackets and quotes.
    private struct Pair: CharacterPair {
        let leading: String
        let trailing: String

        static let defaults: [CharacterPair] = [
            Pair(leading: "(", trailing: ")"),
            Pair(leading: "[", trailing: "]"),
            Pair(leading: "{", trailing: "}"),
            Pair(leading: "\"", trailing: "\""),
            Pair(leading: "'", trailing: "'"),
        ]
    }
}

/// Toolbar above the software keyboard with the keys an iPhone keyboard lacks for editing YAML.
private final class KeyboardAccessory: UIToolbar {
    private weak var textView: TextView?

    init(textView: TextView) {
        self.textView = textView
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 44))

        func button(_ symbol: String, _ label: String, _ action: Selector) -> UIBarButtonItem {
            let item = UIBarButtonItem(image: UIImage(systemName: symbol), style: .plain, target: self, action: action)
            item.accessibilityLabel = label
            return item
        }

        items = [
            button("increase.indent", "Indent", #selector(indent)),
            button("decrease.indent", "Outdent", #selector(outdent)),
            .fixedSpace(16),
            button("arrow.uturn.backward", "Undo", #selector(undo)),
            button("arrow.uturn.forward", "Redo", #selector(redo)),
            .flexibleSpace(),
            button("magnifyingglass", "Find", #selector(showFindNavigator)),
            button("keyboard.chevron.compact.down", "Hide Keyboard", #selector(dismissKeyboard)),
        ]
        sizeToFit()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func indent() {
        textView?.shiftRight()
    }

    @objc private func outdent() {
        textView?.shiftLeft()
    }

    @objc private func undo() {
        textView?.undoManager?.undo()
    }

    @objc private func redo() {
        textView?.undoManager?.redo()
    }

    @objc private func showFindNavigator() {
        textView?.findInteraction?.presentFindNavigator(showingReplace: true)
    }

    @objc private func dismissKeyboard() {
        textView?.resignFirstResponder()
    }
}
