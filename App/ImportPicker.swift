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

extension View {
    func pluginPicker(_ presented: Binding<Bool>, receive: @escaping ([URL]) -> Void) -> some View {
        sheet(isPresented: presented) {
            ImportPicker(multiple: true) { urls in
                presented.wrappedValue = false
                if !urls.isEmpty { receive(urls) }
            }
        }
    }
}
