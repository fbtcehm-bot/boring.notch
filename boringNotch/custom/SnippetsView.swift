//
//  SnippetsView.swift
//  boringNotch
//
//  Notch tab listing saved snippets: click copies, pencil edits, + adds
//  (prefilled from the clipboard).
//

import SwiftUI

struct SnippetsView: View {
    @ObservedObject var manager = SnippetsManager.shared

    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        Group {
            if manager.snippets.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(manager.snippets) { snippet in
                            SnippetCard(snippet: snippet, copied: manager.justCopiedID == snippet.id)
                        }
                        addCard
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 4)
    }

    private var addCard: some View {
        Button(action: { manager.openEditor() }) {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                Text("Add")
            }
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(.gray)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.white.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [4]))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .help("Add a snippet (prefilled from the clipboard)")
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "text.quote")
                .font(.system(size: 24))
                .foregroundStyle(.gray)
            Text("Save texts you copy often: IDs, links, templates")
                .font(.system(.callout, design: .rounded))
                .foregroundStyle(.white)
            Button("Add snippet…") { manager.openEditor() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }
}

private struct SnippetCard: View {
    let snippet: Snippet
    let copied: Bool
    @State private var isHovering = false

    var body: some View {
        let manager = SnippetsManager.shared
        VStack(alignment: .leading, spacing: 2) {
            Text(snippet.label)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(copied ? "Copied ✓" : snippet.text)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(copied ? Color.green : Color.gray)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(isHovering ? 0.12 : 0.06))
        )
        .overlay(alignment: .topTrailing) {
            if isHovering {
                Button(action: { manager.openEditor(for: snippet) }) {
                    Image(systemName: "pencil")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(Circle().fill(Color.black.opacity(0.5)))
                }
                .buttonStyle(PlainButtonStyle())
                .padding(4)
                .help("Edit")
            }
        }
        .scaleEffect(copied ? 0.97 : 1)
        .animation(.smooth(duration: 0.2), value: copied)
        .animation(.smooth(duration: 0.15), value: isHovering)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture { manager.copy(snippet) }
        .help(snippet.text)
        .contextMenu {
            Button("Copy") { manager.copy(snippet) }
            Button("Edit…") { manager.openEditor(for: snippet) }
            Divider()
            Button("Move Left") { manager.move(snippet, by: -1) }
            Button("Move Right") { manager.move(snippet, by: 1) }
            Divider()
            Button("Delete") { manager.delete(snippet) }
        }
    }
}
