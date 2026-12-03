//
//  ArtworkLookup.swift
//  boringNotch
//
//  Album cover fallback via Apple's public iTunes Search API, for tracks
//  whose player doesn't hand out artwork. Results are cached in memory.
//

import Foundation

final class ArtworkLookup: @unchecked Sendable {
    static let shared = ArtworkLookup()

    private let lock = NSLock()
    private var cache: [String: Data] = [:]
    private var misses: Set<String> = []
    private var inFlight: Set<String> = []

    private func key(_ artist: String, _ album: String) -> String {
        "\(artist.lowercased())|\(album.lowercased())"
    }

    func cachedArtwork(artist: String, album: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return cache[key(artist, album)]
    }

    func fetchArtwork(artist: String, album: String) async -> Data? {
        let placeholders: Set<String> = ["", "unknown", "not playing"]
        guard !placeholders.contains(artist.lowercased()) else { return nil }
        let cacheKey = key(artist, album)

        lock.lock()
        if let hit = cache[cacheKey] { lock.unlock(); return hit }
        if misses.contains(cacheKey) || inFlight.contains(cacheKey) { lock.unlock(); return nil }
        inFlight.insert(cacheKey)
        lock.unlock()

        let data = await download(artist: artist, album: album)

        lock.lock()
        inFlight.remove(cacheKey)
        if let data { cache[cacheKey] = data } else { misses.insert(cacheKey) }
        lock.unlock()
        return data
    }

    private func download(artist: String, album: String) async -> Data? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        let term = placeholdersFree(album) ? "\(artist) \(album)" : artist
        components?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: placeholdersFree(album) ? "album" : "musicArtist"),
            URLQueryItem(name: "limit", value: "1"),
        ]
        guard let url = components?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["results"] as? [[String: Any]])?.first,
              let small = first["artworkUrl100"] as? String,
              let artURL = URL(string: small.replacingOccurrences(of: "100x100", with: "600x600")),
              let (image, _) = try? await URLSession.shared.data(from: artURL),
              image.count > 64 else { return nil }
        return image
    }

    private func placeholdersFree(_ album: String) -> Bool {
        !["", "unknown"].contains(album.lowercased())
    }
}
