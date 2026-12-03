//
//  SnippetsManager.swift
//  boringNotch
//
//  Saved text snippets (IDs, links, templates) with a label, copied with one
//  click from the notch. Stored locally in the app's UserDefaults only.
//

import AppKit
import Combine
import SwiftUI

struct Snippet: Identifiable, Codable, Equatable {
    var id = UUID()
    var label: String
    var text: String
}

@MainActor
final class SnippetsManager: ObservableObject {
    static let shared = SnippetsManager()

    @Published private(set) var snippets: [Snippet] = []
    /// The snippet that was just copied, for a short "Copied" badge.
    @Published private(set) var justCopiedID: UUID?

    private let storageKey = "customTextSnippets"
    private var copiedResetTask: Task<Void, Never>?
    private var editorWindow: NSWindow?

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode([Snippet].self, from: data) {
            snippets = saved
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(snippets) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    // MARK: - Actions

    func copy(_ snippet: Snippet) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(snippet.text, forType: .string)

        justCopiedID = snippet.id
        copiedResetTask?.cancel()
        copiedResetTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            await MainActor.run { self.justCopiedID = nil }
        }
    }

    func upsert(_ snippet: Snippet) {
        if let index = snippets.firstIndex(where: { $0.id == snippet.id }) {
            snippets[index] = snippet
        } else {
            snippets.append(snippet)
        }
        save()
    }

    func delete(_ snippet: Snippet) {
        snippets.removeAll { $0.id == snippet.id }
        save()
    }

    func move(_ snippet: Snippet, by offset: Int) {
        guard let index = snippets.firstIndex(of: snippet) else { return }
        let target = min(max(index + offset, 0), snippets.count - 1)
        guard target != index else { return }
        snippets.swapAt(index, target)
        save()
    }

    // MARK: - Editor window
    //
    // The notch panel can't take keyboard focus, so adding and editing
    // happens in a small regular window.

    /// Opens the editor. With nil, starts a new snippet prefilled from the clipboard.
    func openEditor(for snippet: Snippet? = nil) {
        let draft: Snippet
        let isNew: Bool
        if let snippet {
            draft = snippet
            isNew = false
        } else {
            let clipboard = NSPasteboard.general.string(forType: .string)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            draft = Snippet(label: "", text: clipboard.count <= 2000 ? clipboard : "")
            isNew = true
        }

        editorWindow?.close()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 260),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = isNew ? "New Snippet" : "Edit Snippet"
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.contentView = NSHostingView(
            rootView: SnippetEditorView(
                draft: draft,
                isNew: isNew,
                onSave: { [weak self, weak window] saved in
                    self?.upsert(saved)
                    window?.close()
                },
                onDelete: { [weak self, weak window] deleted in
                    self?.delete(deleted)
                    window?.close()
                },
                onCancel: { [weak window] in window?.close() }
            )
        )
        window.center()
        editorWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

private struct SnippetEditorView: View {
    @State var draft: Snippet
    let isNew: Bool
    let onSave: (Snippet) -> Void
    let onDelete: (Snippet) -> Void
    let onCancel: () -> Void

    private var canSave: Bool {
        !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Label")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("e.g. Ad account ID", text: $draft.label)
                .textFieldStyle(.roundedBorder)

            Text("Text to copy")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $draft.text)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 90)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.3)))

            HStack {
                if !isNew {
                    Button("Delete", role: .destructive) { onDelete(draft) }
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    var saved = draft
                    saved.text = saved.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if saved.label.trimmingCharacters(in: .whitespaces).isEmpty {
                        saved.label = String(saved.text.prefix(30))
                    }
                    onSave(saved)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(16)
        .frame(width: 380)
    }
}
