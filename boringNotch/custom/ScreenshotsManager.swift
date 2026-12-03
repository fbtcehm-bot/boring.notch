//
//  ScreenshotsManager.swift
//  boringNotch
//
//  Finds the most recent screenshots in the user's screenshot folder.
//  The app is sandboxed, so the folder has to be picked once by the user;
//  access is then kept with a security-scoped bookmark.
//

import AppKit
import Combine
import Foundation
import ImageIO

struct ScreenshotItem: Identifiable, Equatable {
    let url: URL
    let date: Date
    var id: URL { url }
}

@MainActor
final class ScreenshotsManager: ObservableObject {
    static let shared = ScreenshotsManager()

    /// How many screenshots the panel shows.
    static let maxItems = 4

    @Published private(set) var folderURL: URL?
    @Published private(set) var items: [ScreenshotItem] = []
    @Published private(set) var thumbnails: [URL: NSImage] = [:]

    private let bookmarkKey = "customScreenshotsFolderBookmark"
    private var isAccessing = false
    private var watcher: DispatchSourceFileSystemObject?
    private var refreshWork: DispatchWorkItem?

    private init() {
        restoreFolder()
    }

    // MARK: - Folder

    /// Where macOS saves screenshots (System "Screenshot" app setting), or ~/Desktop.
    nonisolated static func systemScreenshotFolder() -> URL {
        let home: String
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            home = String(cString: dir)
        } else {
            home = NSHomeDirectory()
        }
        if let location = CFPreferencesCopyAppValue("location" as CFString, "com.apple.screencapture" as CFString) as? String,
           !location.isEmpty {
            let expanded = location.hasPrefix("~") ? home + String(location.dropFirst()) : location
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("Desktop", isDirectory: true)
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use This Folder"
        panel.message = "Choose the folder where your screenshots are saved"
        panel.directoryURL = folderURL ?? Self.systemScreenshotFolder()
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.setFolder(url) }
        }
    }

    private func setFolder(_ url: URL) {
        do {
            let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(data, forKey: bookmarkKey)
        } catch {
            NSLog("❌ ScreenshotsManager: failed to bookmark \(url.path): \(error.localizedDescription)")
        }
        startUsing(url)
    }

    private func restoreFolder() {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            UserDefaults.standard.removeObject(forKey: bookmarkKey)
            return
        }
        if isStale, let fresh = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: bookmarkKey)
        }
        startUsing(url)
    }

    private func startUsing(_ url: URL) {
        stopWatching()
        if isAccessing, let old = folderURL {
            old.stopAccessingSecurityScopedResource()
        }
        isAccessing = url.startAccessingSecurityScopedResource()
        folderURL = url
        thumbnails = [:]
        startWatching(url)
        refresh()
    }

    // MARK: - Watching

    private func startWatching(_ url: URL) {
        let fd = Darwin.open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.scheduleRefresh() }
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        watcher = source
    }

    private func stopWatching() {
        watcher?.cancel()
        watcher = nil
    }

    private func scheduleRefresh() {
        // macOS writes the screenshot in a few steps; wait for it to settle.
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    // MARK: - Scanning

    func refresh() {
        guard let folder = folderURL else { return }
        let limit = Self.maxItems
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Self.scan(folder: folder, limit: limit)
            var newThumbs: [URL: NSImage] = [:]
            for item in found {
                if let image = Self.makeThumbnail(for: item.url, maxPixel: 320) {
                    newThumbs[item.url] = image
                }
            }
            Task { @MainActor in
                self.items = found
                self.thumbnails = newThumbs
            }
        }
    }

    nonisolated private static func scan(folder: URL, limit: Int) -> [ScreenshotItem] {
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "pdf"]
        let items: [ScreenshotItem] = urls.compactMap { url in
            guard imageExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  isScreenshot(url) else { return nil }
            return ScreenshotItem(url: url, date: values.creationDate ?? .distantPast)
        }
        return Array(items.sorted { $0.date > $1.date }.prefix(limit))
    }

    /// macOS tags screenshots with the kMDItemIsScreenCapture attribute.
    /// Fall back to the usual file name prefixes (English and Russian).
    nonisolated private static func isScreenshot(_ url: URL) -> Bool {
        let attr = "com.apple.metadata:kMDItemIsScreenCapture"
        if getxattr(url.path, attr, nil, 0, 0, 0) > 0 {
            return true
        }
        let name = url.lastPathComponent.lowercased()
        let prefixes = ["screenshot", "screen shot", "снимок экрана", "cleanshot"]
        return prefixes.contains { name.hasPrefix($0) }
    }

    nonisolated private static func makeThumbnail(for url: URL, maxPixel: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    // MARK: - Actions

    func open(_ item: ScreenshotItem) {
        NSWorkspace.shared.open(item.url)
    }

    func revealInFinder(_ item: ScreenshotItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func copyToClipboard(_ item: ScreenshotItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        var objects: [NSPasteboardWriting] = [item.url as NSURL]
        if let image = NSImage(contentsOf: item.url) {
            objects.insert(image, at: 0)
        }
        pasteboard.writeObjects(objects)
    }

    func moveToTrash(_ item: ScreenshotItem) {
        do {
            try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
        } catch {
            NSLog("❌ ScreenshotsManager: failed to trash \(item.url.path): \(error.localizedDescription)")
        }
        refresh()
    }
}
