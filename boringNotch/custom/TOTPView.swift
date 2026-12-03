//
//  TOTPView.swift
//  boringNotch
//
//  Notch tab with 2FA codes: click a card to copy the current code,
//  pencil edits, + adds a key (typed in a separate window).
//

import SwiftUI

struct TOTPView: View {
    @ObservedObject var manager = TOTPManager.shared

    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        Group {
            if manager.accounts.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(manager.accounts) { account in
                            TOTPCard(account: account, now: manager.now,
                                     copied: manager.justCopiedID == account.id)
                        }
                        addCard
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 4)
        .onAppear { manager.start() }
        .onDisappear { manager.stop() }
    }

    private var addCard: some View {
        Button(action: { manager.openEditor() }) {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                Text("Add")
            }
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(.gray)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.white.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [4]))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .help("Add a 2FA key")
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "lock.shield")
                .font(.system(size: 24))
                .foregroundStyle(.gray)
            Text("Two-factor codes, right in the notch")
                .font(.system(.callout, design: .rounded))
                .foregroundStyle(.white)
            Button("Add key…") { manager.openEditor() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }
}

private struct TOTPCard: View {
    let account: TOTPAccount
    let now: Date
    let copied: Bool
    @State private var isHovering = false

    private var formattedCode: String {
        let code = account.code(at: now)
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }

    var body: some View {
        let manager = TOTPManager.shared
        let remaining = account.secondsRemaining(at: now)
        let fraction = Double(remaining) / Double(max(account.period, 1))
        let urgent = remaining <= 5

        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(account.title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(copied ? "Copied ✓" : formattedCode)
                    .font(.system(size: copied ? 12 : 16, weight: .bold, design: .monospaced))
                    .foregroundStyle(copied ? Color.green : (urgent ? Color.red : Color.white))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !account.subtitle.isEmpty {
                    Text(account.subtitle)
                        .font(.system(size: 9, design: .rounded))
                        .foregroundStyle(.gray)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            ZStack {
                Circle().stroke(Color.white.opacity(0.1), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(urgent ? Color.red : Color.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 1), value: fraction)
                Text("\(remaining)")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.gray)
            }
            .frame(width: 22, height: 22)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(isHovering ? 0.12 : 0.06))
        )
        .overlay(alignment: .topTrailing) {
            if isHovering {
                Button(action: { manager.openEditor(for: account) }) {
                    Image(systemName: "pencil")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Circle().fill(Color.black.opacity(0.6)))
                }
                .buttonStyle(PlainButtonStyle())
                .padding(2)
                .help("Edit")
            }
        }
        .scaleEffect(copied ? 0.97 : 1)
        .animation(.smooth(duration: 0.2), value: copied)
        .animation(.smooth(duration: 0.15), value: isHovering)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture { manager.copy(account) }
        .help("Click to copy the code")
        .contextMenu {
            Button("Copy Code") { manager.copy(account) }
            Button("Edit…") { manager.openEditor(for: account) }
        }
    }
}
