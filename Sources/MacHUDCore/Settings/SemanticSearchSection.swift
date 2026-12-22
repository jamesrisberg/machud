import AppKit
import SwiftUI

struct SemanticSearchSection: View {
    @ObservedObject var search: SemanticSearch
    @State private var removal: Removal?

    private enum Removal: Identifiable {
        case folder(String), index, everything
        var id: String { title }
        var title: String {
            switch self {
            case .folder: "Remove folder and clear index?"
            case .index: "Delete semantic index?"
            case .everything: "Remove model and index?"
            }
        }
        var detail: String {
            switch self {
            case .folder: "This clears all derived search data. Build the index again for any remaining folders. Original files stay in place."
            case .index: "This removes indexed text and vectors. You keep the model, folder list and original files."
            case .everything: "This turns semantic search off and removes MacHUD’s helper, model and index. Your folders and original files stay in place."
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Add Folder"
        if panel.runModal() == .OK, let url = panel.url { search.perform("add", path: url.path) }
    }

    var body: some View {
        Section("Experimental") {
            Toggle(isOn: Binding(get: { search.scope.enabled }, set: { value in
                search.perform(value ? "enable" : "disable")
            })) {
                Label("Semantic Search", systemImage: "sparkle.magnifyingglass")
                Text("Find files by describing them. Only searches beginning with meaning: use the model.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(!SemanticSearch.supported || search.loadFailed)
            if !SemanticSearch.supported {
                Text(SemanticSearch.hint("unsupported"))
            } else if search.scope.enabled {
                model
                folders
                indexing
                usage
            } else if search.installed {
                Text("Disabled. The model and local index are kept until you remove them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let work = search.work {
                HStack {
                    VStack(alignment: .leading) {
                        Text(work).font(.callout)
                        if let progress = search.progress {
                            ProgressView(value: progress)
                            Text(progress, format: .percent.precision(.fractionLength(0))).font(.caption).monospacedDigit()
                        } else { ProgressView().controlSize(.small) }
                    }
                    if search.canCancelDownload {
                        Button("Cancel") { search.perform("cancel") }
                    } else if search.canPause {
                        Button("Pause") { search.perform("pause") }
                    }
                }
            }
            if let error = search.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
            }
            if search.installed || search.indexBytes > 0 || search.loadFailed || search.settings.purgePending {
                HStack {
                    if search.indexBytes > 0 {
                        Button("Delete Index…", role: .destructive) { removal = .index }
                    }
                    if search.installed || search.loadFailed || search.settings.purgePending {
                        Button("Remove Model and Index…", role: .destructive) { removal = .everything }
                    }
                }
                .disabled(search.work != nil)
            }
        }
        .alert(item: $removal) { item in
            Alert(title: Text(item.title), message: Text(item.detail), primaryButton: .destructive(Text("Remove")) {
                switch item {
                case .folder(let path): search.perform("remove", path: path)
                case .index: search.perform("purge", confirmed: true)
                case .everything: search.perform("uninstall", confirmed: true)
                }
            }, secondaryButton: .cancel())
        }
    }

    private var model: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Local model").fontWeight(.medium)
                Spacer()
                if search.installed {
                    Label("Installed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else {
                    Button("Download · 874 MB") { search.perform("download") }
                        .disabled(search.work != nil)
                }
            }
            Text("Downloads DigUp’s signed helper from GitHub and EmbeddingGemma 2 from Hugging Face. Searches run on this Mac. First use can take several seconds.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Link("DigUp 0.6.2", destination: URL(string: "https://github.com/ARahim3/DigUp/releases/tag/v0.6.2")!)
                Link("Model details", destination: URL(string: "https://huggingface.co/ggml-org/embeddinggemma-2-GGUF")!)
            }.font(.caption)
        }
    }

    private var folders: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Semantic search folders").fontWeight(.medium)
                Spacer()
                Button("Add Folder…", action: chooseFolder).disabled(search.work != nil)
            }
            Text("Choose folders separately from Spotlight. DigUp reads supported documents, images, screenshots, audio and video. The index stores paths, extracted text and vectors locally. Choose only folders you want indexed.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(search.scope.roots, id: \.self) { path in
                HStack {
                    Label((path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle).help(path)
                    Spacer()
                    Button("Remove…") { removal = .folder(path) }.disabled(search.work != nil)
                }
            }
        }
    }

    private var indexing: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Local index").fontWeight(.medium)
                Spacer()
                Button(search.settings.paused ? "Resume Indexing" : search.settings.updated == nil ? "Build Index" : "Refresh Index") {
                    search.perform("refresh")
                }
                .disabled(!search.installed || search.scope.roots.isEmpty || search.work != nil)
            }
            if let updated = search.settings.updated {
                Text("\(search.settings.indexed) of \(search.settings.files) files searchable · \(ByteCountFormatter.string(fromByteCount: search.indexBytes, countStyle: .file)) · Updated \(updated.formatted())")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Build after choosing folders. Refresh to include new or changed files. Indexing can use significant energy and disk space.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var usage: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("How to search").fontWeight(.medium)
            Text("meaning: payment failed").font(.system(.body, design: .monospaced)).textSelection(.enabled)
            Text("Type this in the search bar to find a declined transaction. Possible matches can be wrong. Use in: for indexed text or name: for filenames. Press ⌘Y to preview a file.")
                .font(.caption).foregroundStyle(.secondary)
            if search.availability == "ready" {
                Button("Try Semantic Search") { search.openSearch() }
            }
        }
    }
}
