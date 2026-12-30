import SwiftUI
import ChecksumKit

struct ChecksumTool: View {
    let file: URL
    @State private var showing = false
    @AppStorage("enableChecksum") private var enabled = false

    var body: some View {
        if enabled {
            Button { showing = true } label: {
                Label("校验 SHA-256", systemImage: "checkmark.shield")
            }
            .sheet(isPresented: $showing) { ChecksumPanel(file: file) }
        }
    }
}

private struct ChecksumPanel: View {
    let file: URL
    @Environment(\.dismiss) private var dismiss
    @State private var digest = ""
    @State private var expected = ""
    @State private var failure = ""
    @State private var fraction = 0.0

    private func run() async {
        let url = file
        let task = Task.detached(priority: .userInitiated) {
            try ChecksumPlugin().calculate(url) { ratio in
                Task { @MainActor in fraction = ratio }
            }
        }
        do {
            digest = try await withTaskCancellationHandler(operation: {
                try await task.value
            }, onCancel: { task.cancel() })
        } catch is CancellationError {
        } catch { failure = error.localizedDescription }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("本地文件") {
                    Text(file.lastPathComponent)
                    Text(file.sizeLabel).foregroundStyle(.secondary)
                }
                Section("SHA-256") {
                    if !failure.isEmpty {
                        Text(failure).foregroundStyle(.red)
                    } else if digest.isEmpty {
                        ProgressView(value: fraction)
                    } else {
                        Text(digest).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                        Button("复制校验值", systemImage: "doc.on.doc") { UIPasteboard.general.string = digest }
                    }
                }
                Section {
                    TextField("粘贴原作者提供的校验值", text: $expected, axis: .vertical)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    if !expected.isEmpty && !digest.isEmpty {
                        if ChecksumPlugin().matches(expected, digest: digest) {
                            Label("校验值一致", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Label("校验值不一致，请核对文件和版本", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                    }
                } footer: {
                    Text("仅比对文件内容。校验一致不能证明来源可信或代码安全。")
                }
            }
            .navigationTitle("文件校验")
            .toolbar { Button("完成") { dismiss() } }
            .task { await run() }
        }
    }
}
