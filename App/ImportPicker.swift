import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ImportPicker: UIViewControllerRepresentable {
    let finish: ([URL]) -> Void

    private let multiple: Bool

    init(_ single: @escaping (URL?) -> Void) {
        multiple = false
        finish = { single($0.first) }
    }

    init(multiple: Bool, finish: @escaping ([URL]) -> Void) {
        self.multiple = multiple
        self.finish = finish
    }

    func makeCoordinator() -> Coordinator { Coordinator(finish) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Copy mode also works when a re-signed app cannot open files in place.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = multiple
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finish: ([URL]) -> Void
        init(_ finish: @escaping ([URL]) -> Void) { self.finish = finish }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish([])
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls)
        }
    }
}

/// Run the import after dismissal so error alerts have a presenter.
private struct PluginPicker: ViewModifier {
    @Binding var presented: Bool
    let receive: ([URL]) -> Void
    @State private var pending: [URL] = []

    func body(content: Content) -> some View {
        content.sheet(isPresented: $presented, onDismiss: {
            let urls = pending
            pending = []
            if !urls.isEmpty { receive(urls) }
        }) {
            ImportPicker(multiple: true) { urls in
                pending = urls
                presented = false
            }
        }
    }
}

extension View {
    func pluginPicker(_ presented: Binding<Bool>, receive: @escaping ([URL]) -> Void) -> some View {
        modifier(PluginPicker(presented: presented, receive: receive))
    }
}
