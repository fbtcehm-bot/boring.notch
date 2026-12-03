//
//  ScreenshotsView.swift
//  boringNotch
//
//  Notch tab with the latest screenshots: click to open, drag into any app,
//  right-click for more actions.
//

import SwiftUI
import UniformTypeIdentifiers

struct ScreenshotsView: View {
    @ObservedObject var manager = ScreenshotsManager.shared

    var body: some View {
        Group {
            if manager.folderURL == nil {
                chooseFolderPrompt
            } else if manager.items.isEmpty {
                emptyState
            } else {
                grid
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 4)
        .onAppear { manager.refresh() }
    }

    private var grid: some View {
        HStack(spacing: 10) {
            ForEach(manager.items) { item in
                ScreenshotThumbnail(item: item, image: manager.thumbnails[item.url])
            }
            ForEach(0..<max(0, ScreenshotsManager.maxItems - manager.items.count), id: \.self) { _ in
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.white.opacity(0.04))
                    .aspectRatio(16.0 / 10.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var chooseFolderPrompt: some View {
        VStack(spacing: 8) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 26))
                .foregroundStyle(.gray)
            Text("Show your latest screenshots here")
                .foregroundStyle(.white)
            Button("Choose screenshots folder…") { manager.chooseFolder() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .font(.system(.callout, design: .rounded))
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 26))
            Text("No screenshots yet. Press ⇧⌘4 to take one.")
            Button("Change folder…") { manager.chooseFolder() }
                .buttonStyle(.link)
                .controlSize(.small)
        }
        .font(.system(.callout, design: .rounded))
        .foregroundStyle(.gray)
    }
}

private struct ScreenshotThumbnail: View {
    let item: ScreenshotItem
    let image: NSImage?
    @State private var isHovering = false

    var body: some View {
        let manager = ScreenshotsManager.shared
        // The rectangle sets the size; the image only fills it, so a large
        // screenshot can never push the row wider than the panel.
        RoundedRectangle(cornerRadius: 10)
            .fill(Color.white.opacity(0.06))
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(item.date, style: .relative)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.6)))
                    .padding(5)
                    .opacity(isHovering ? 1 : 0)
            }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(isHovering ? 0.5 : 0.12), lineWidth: 1)
        )
        .scaleEffect(isHovering ? 1.04 : 1)
        .animation(.smooth(duration: 0.2), value: isHovering)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture { manager.open(item) }
        .onDrag {
            NSItemProvider(contentsOf: item.url) ?? NSItemProvider(object: item.url as NSURL)
        }
        .help(item.url.lastPathComponent)
        .contextMenu {
            Button("Open") { manager.open(item) }
            Button("Copy") { manager.copyToClipboard(item) }
            Button("Show in Finder") { manager.revealInFinder(item) }
            Divider()
            Button("Move to Trash") { manager.moveToTrash(item) }
            Divider()
            Button("Change Screenshots Folder…") { manager.chooseFolder() }
        }
    }
}
