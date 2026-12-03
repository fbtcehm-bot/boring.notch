//
//  TOTPManager.swift
//  boringNotch
//
//  Two-factor codes (TOTP, RFC 6238) — the same codes Google Authenticator
//  shows. Secrets live in the macOS Keychain, never in plain files.
//  Codes are computed locally; nothing is sent over the network.
//

import AppKit
import Combine
import CoreImage
import CryptoKit
import Foundation
import Security
import SwiftUI

struct TOTPAccount: Identifiable, Codable, Equatable {
    enum Algorithm: String, Codable { case sha1, sha256, sha512 }

    var id = UUID()
    var issuer: String
    var name: String
    var secret: Data          // raw key bytes
    var digits: Int = 6
    var period: Int = 30
    var algorithm: Algorithm = .sha1

    var title: String { issuer.isEmpty ? name : issuer }
    var subtitle: String { issuer.isEmpty ? "" : name }

    func code(at date: Date = Date()) -> String {
        let counter = UInt64(date.timeIntervalSince1970) / UInt64(max(period, 1))
        var bigEndian = counter.bigEndian
        let message = Data(bytes: &bigEndian, count: MemoryLayout<UInt64>.size)
        let key = SymmetricKey(data: secret)

        let mac: [UInt8]
        switch algorithm {
        case .sha1: mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: mac = Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: mac = Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }

        let offset = Int(mac[mac.count - 1] & 0x0f)
        let truncated = (UInt32(mac[offset] & 0x7f) << 24)
            | (UInt32(mac[offset + 1]) << 16)
            | (UInt32(mac[offset + 2]) << 8)
            | UInt32(mac[offset + 3])
        var modulo: UInt32 = 1
        for _ in 0..<digits { modulo *= 10 }
        let value = truncated % modulo
        return String(format: "%0\(digits)u", value)
    }

    /// Seconds left before the code changes.
    func secondsRemaining(at date: Date = Date()) -> Int {
        period - Int(date.timeIntervalSince1970) % max(period, 1)
    }
}

@MainActor
final class TOTPManager: ObservableObject {
    static let shared = TOTPManager()

    @Published private(set) var accounts: [TOTPAccount] = []
    @Published private(set) var now = Date()
    @Published private(set) var justCopiedID: UUID?
    @Published var lastError: String?

    private var timer: Timer?
    private var viewers = 0
    private var copiedResetTask: Task<Void, Never>?
    private var editorWindow: NSWindow?

    private init() {
        accounts = Keychain.load()
    }

    // MARK: - Ticking (only while the tab is visible)

    func start() {
        viewers += 1
        now = Date()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
    }

    func stop() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Actions

    func copy(_ account: TOTPAccount) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(account.code(), forType: .string)
        justCopiedID = account.id
        copiedResetTask?.cancel()
        copiedResetTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            await MainActor.run { self.justCopiedID = nil }
        }
    }

    func add(_ newAccounts: [TOTPAccount]) {
        accounts.append(contentsOf: newAccounts)
        persist()
    }

    func update(_ account: TOTPAccount) {
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[index] = account
        persist()
    }

    func delete(_ account: TOTPAccount) {
        accounts.removeAll { $0.id == account.id }
        persist()
    }

    private func persist() {
        if !Keychain.save(accounts) {
            lastError = "Could not save to the Keychain"
        }
    }

    // MARK: - Editor window (the notch panel can't take keyboard input)

    func openEditor(for account: TOTPAccount? = nil) {
        editorWindow?.close()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = account == nil ? "Add 2FA Account" : "Edit 2FA Account"
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.contentView = NSHostingView(
            rootView: TOTPEditorView(
                existing: account,
                onAdd: { [weak self, weak window] list in
                    self?.add(list)
                    window?.close()
                },
                onUpdate: { [weak self, weak window] updated in
                    self?.update(updated)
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

// MARK: - Keychain storage

private enum Keychain {
    static let service = "Boring Notch 2FA"
    static let account = "accounts"

    static func load() -> [TOTPAccount] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let list = try? JSONDecoder().decode([TOTPAccount].self, from: data) else { return [] }
        return list
    }

    static func save(_ accounts: [TOTPAccount]) -> Bool {
        guard let data = try? JSONEncoder().encode(accounts) else { return false }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            add[kSecAttrLabel as String] = "Boring Notch 2FA accounts"
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }
}

// MARK: - Parsing secrets, otpauth:// links and Google Authenticator exports

enum TOTPImport {
    enum ImportError: LocalizedError {
        case invalidSecret, invalidLink, noQRCode, unsupported
        var errorDescription: String? {
            switch self {
            case .invalidSecret: return "That doesn't look like a valid key (letters A–Z and digits 2–7)."
            case .invalidLink: return "Couldn't read that otpauth link."
            case .noQRCode: return "No QR code found in that image."
            case .unsupported: return "Only time-based (TOTP) codes are supported."
            }
        }
    }

    /// Accepts a base32 key, an otpauth://totp/… link, or an
    /// otpauth-migration://… link from Google Authenticator's "Transfer accounts".
    static func parse(_ input: String, issuer: String, name: String) throws -> [TOTPAccount] {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("otpauth-migration://") {
            return try parseMigration(text)
        }
        if text.lowercased().hasPrefix("otpauth://") {
            return [try parseOTPAuth(text, fallbackIssuer: issuer, fallbackName: name)]
        }
        guard let secret = base32Decode(text), !secret.isEmpty else { throw ImportError.invalidSecret }
        return [TOTPAccount(issuer: issuer, name: name, secret: secret)]
    }

    static func parseOTPAuth(_ link: String, fallbackIssuer: String, fallbackName: String) throws -> TOTPAccount {
        guard let components = URLComponents(string: link), components.host?.lowercased() == "totp" else {
            if URLComponents(string: link)?.host?.lowercased() == "hotp" { throw ImportError.unsupported }
            throw ImportError.invalidLink
        }
        let items = Dictionary((components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") },
                               uniquingKeysWith: { first, _ in first })
        guard let secret = items["secret"].flatMap(base32Decode), !secret.isEmpty else { throw ImportError.invalidSecret }

        var label = components.path
        if label.hasPrefix("/") { label.removeFirst() }
        label = label.removingPercentEncoding ?? label
        var labelIssuer = ""
        var name = label
        if let colon = label.firstIndex(of: ":") {
            labelIssuer = String(label[..<colon])
            name = String(label[label.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }

        var account = TOTPAccount(
            issuer: fallbackIssuer.isEmpty ? (items["issuer"] ?? labelIssuer) : fallbackIssuer,
            name: fallbackName.isEmpty ? name : fallbackName,
            secret: secret
        )
        if let digits = items["digits"].flatMap(Int.init), [6, 7, 8].contains(digits) { account.digits = digits }
        if let period = items["period"].flatMap(Int.init), period > 0 { account.period = period }
        switch items["algorithm"]?.uppercased() {
        case "SHA256": account.algorithm = .sha256
        case "SHA512": account.algorithm = .sha512
        default: break
        }
        return account
    }

    /// Google Authenticator export: otpauth-migration://offline?data=<base64 protobuf>
    static func parseMigration(_ link: String) throws -> [TOTPAccount] {
        guard let components = URLComponents(string: link),
              let raw = components.queryItems?.first(where: { $0.name == "data" })?.value else { throw ImportError.invalidLink }
        var base64 = raw.replacingOccurrences(of: " ", with: "+")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let payload = Data(base64Encoded: base64) else { throw ImportError.invalidLink }

        var accounts: [TOTPAccount] = []
        var reader = ProtoReader(data: payload)
        while let (field, value) = reader.next() {
            guard field == 1, case .bytes(let entry) = value else { continue }
            var inner = ProtoReader(data: entry)
            var secret = Data(), name = "", issuer = "", algorithm = 1, digits = 1, type = 2
            while let (f, v) = inner.next() {
                switch (f, v) {
                case (1, .bytes(let d)): secret = d
                case (2, .bytes(let d)): name = String(decoding: d, as: UTF8.self)
                case (3, .bytes(let d)): issuer = String(decoding: d, as: UTF8.self)
                case (4, .varint(let n)): algorithm = Int(n)
                case (5, .varint(let n)): digits = Int(n)
                case (6, .varint(let n)): type = Int(n)
                default: break
                }
            }
            guard type == 2, !secret.isEmpty else { continue } // TOTP only
            if issuer.isEmpty, let colon = name.firstIndex(of: ":") {
                issuer = String(name[..<colon])
                name = String(name[name.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            } else if !issuer.isEmpty, name.hasPrefix(issuer + ":") {
                name = String(name.dropFirst(issuer.count + 1)).trimmingCharacters(in: .whitespaces)
            }
            var account = TOTPAccount(issuer: issuer, name: name, secret: secret)
            account.digits = digits == 2 ? 8 : 6
            account.algorithm = algorithm == 2 ? .sha256 : (algorithm == 3 ? .sha512 : .sha1)
            accounts.append(account)
        }
        guard !accounts.isEmpty else { throw ImportError.unsupported }
        return accounts
    }

    /// Reads the first QR code in an image file (e.g. a screenshot of a setup or export QR).
    static func readQRCode(from url: URL) throws -> String {
        guard let image = CIImage(contentsOf: url),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { throw ImportError.noQRCode }
        let message = detector.features(in: image)
            .compactMap { ($0 as? CIQRCodeFeature)?.messageString }
            .first { $0.lowercased().hasPrefix("otpauth") }
        guard let message else { throw ImportError.noQRCode }
        return message
    }

    static func base32Decode(_ string: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var lookup: [Character: UInt8] = [:]
        for (index, char) in alphabet.enumerated() { lookup[char] = UInt8(index) }

        let cleaned = string.uppercased().filter { !" -=\n\t".contains($0) }
        guard !cleaned.isEmpty else { return nil }
        var buffer: UInt32 = 0
        var bits = 0
        var output = Data()
        for char in cleaned {
            guard let value = lookup[char] else { return nil }
            buffer = (buffer << 5) | UInt32(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((buffer >> UInt32(bits)) & 0xff))
            }
        }
        return output
    }
}

/// Minimal protobuf reader: varints and length-delimited fields only.
private struct ProtoReader {
    enum Value { case varint(UInt64), bytes(Data) }

    private let bytes: [UInt8]
    private var index = 0

    init(data: Data) { bytes = Array(data) }

    private mutating func readVarint() -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while index < bytes.count, shift < 64 {
            let byte = bytes[index]
            index += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        return nil
    }

    mutating func next() -> (Int, Value)? {
        while index < bytes.count {
            guard let key = readVarint() else { return nil }
            let field = Int(key >> 3)
            switch key & 0x7 {
            case 0:
                guard let value = readVarint() else { return nil }
                return (field, .varint(value))
            case 2:
                guard let length = readVarint(), index + Int(length) <= bytes.count else { return nil }
                let data = Data(bytes[index..<index + Int(length)])
                index += Int(length)
                return (field, .bytes(data))
            case 1: index += 8
            case 5: index += 4
            default: return nil
            }
        }
        return nil
    }
}

// MARK: - Editor

private struct TOTPEditorView: View {
    let existing: TOTPAccount?
    let onAdd: ([TOTPAccount]) -> Void
    let onUpdate: (TOTPAccount) -> Void
    let onDelete: (TOTPAccount) -> Void
    let onCancel: () -> Void

    @State private var issuer = ""
    @State private var name = ""
    @State private var key = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if existing == nil {
                Text("Paste the setup key (the text under the QR code on the site), an otpauth:// link, or import a QR code image — including a Google Authenticator “Transfer accounts” QR.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Service, e.g. Google Ads", text: $issuer)
                .textFieldStyle(.roundedBorder)
            TextField("Account (optional), e.g. you@example.com", text: $name)
                .textFieldStyle(.roundedBorder)
            if existing == nil {
                SecureField("Secret key or otpauth:// link", text: $key)
                    .textFieldStyle(.roundedBorder)
                Button("Import QR code from image…", action: importQR)
                    .controlSize(.small)
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Spacer(minLength: 0)
            HStack {
                if let existing {
                    Button("Delete", role: .destructive) { onDelete(existing) }
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Add" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(existing == nil && key.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 420, height: 300)
        .onAppear {
            if let existing {
                issuer = existing.issuer
                name = existing.name
            }
        }
    }

    private func save() {
        if var existing {
            existing.issuer = issuer
            existing.name = name
            onUpdate(existing)
            return
        }
        do {
            let accounts = try TOTPImport.parse(key, issuer: issuer, name: name)
            onAdd(accounts)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func importQR() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a screenshot or photo of the 2FA QR code"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let message = try TOTPImport.readQRCode(from: url)
            let accounts = try TOTPImport.parse(message, issuer: issuer, name: name)
            onAdd(accounts)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
