//
//  SystemStatsView.swift
//  boringNotch
//
//  Notch tab: live CPU / memory / disk / network on the left (click opens
//  Activity Monitor), the 5 busiest apps with force quit on the right.
//

import SwiftUI

struct SystemStatsView: View {
    @ObservedObject var stats = SystemStatsManager.shared

    var body: some View {
        HStack(spacing: 10) {
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    RingTile(title: "CPU", value: stats.cpuUsage, detail: nil, history: stats.cpuHistory)
                    RingTile(title: "Memory", value: stats.memoryUsage,
                             detail: "\(bytes(stats.memoryUsed)) of \(bytes(stats.memoryTotal))", history: nil)
                }
                GridRow {
                    RingTile(title: "Disk", value: stats.diskUsage,
                             detail: "\(bytes(UInt64(max(0, stats.diskTotal - stats.diskUsed)))) free", history: nil)
                    NetworkTile(download: stats.downloadRate, upload: stats.uploadRate)
                }
            }
            .frame(width: 300)
            .contentShape(Rectangle())
            .onTapGesture { stats.openActivityMonitor() }
            .help("Open Activity Monitor")

            TopAppsList(stats: stats)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 4)
        .onAppear { stats.start() }
        .onDisappear { stats.stop() }
    }

    private func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }
}

/// Colour that goes green → yellow → red as usage grows.
private func usageColor(_ value: Double) -> Color {
    switch value {
    case ..<0.6: return .green
    case ..<0.85: return .yellow
    default: return .red
    }
}

private struct TileBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05))
    }
}

private struct RingTile: View {
    let title: String
    let value: Double
    let detail: String?
    let history: [Double]?

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.1), lineWidth: 4)
                Circle()
                    .trim(from: 0, to: max(0.001, min(value, 1)))
                    .stroke(usageColor(value), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.smooth(duration: 0.6), value: value)
                Text("\(Int((value * 100).rounded()))")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                if let history {
                    Sparkline(values: history)
                        .frame(height: 14)
                } else if let detail {
                    Text(detail)
                        .font(.system(size: 9, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.gray)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TileBackground())
    }
}

private struct NetworkTile: View {
    let download: Double
    let upload: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row(icon: "arrow.down", color: .blue, rate: download)
            row(icon: "arrow.up", color: .orange, rate: upload)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(TileBackground())
    }

    private func row(icon: String, color: Color, rate: Double) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(color)
            Text(ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file) + "/s")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
        }
    }
}

private struct TopAppsList: View {
    @ObservedObject var stats: SystemStatsManager

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if stats.topApps.isEmpty {
                Text("Measuring apps…")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.gray)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForEach(stats.topApps) { app in
                    AppRow(app: app, icon: stats.appIcons[app.path], stats: stats)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(6)
        .background(TileBackground())
    }
}

private struct AppRow: View {
    let app: AppUsage
    let icon: NSImage?
    let stats: SystemStatsManager

    @State private var confirming = false

    private var memoryColor: Color {
        let share = Double(app.memory) / Double(max(stats.memoryTotal, 1))
        switch share {
        case ..<0.08: return .green
        case ..<0.2: return .yellow
        default: return .red
        }
    }
    @State private var isHovering = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 16, height: 16)
            }
            Text(app.name)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            // RAM used by the app (all its processes), coloured by share of total RAM.
            Text(ByteCountFormatter.string(fromByteCount: Int64(app.memory), countStyle: .memory))
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(memoryColor)
                .frame(minWidth: 52, alignment: .trailing)

            Button(action: tapQuit) {
                if confirming {
                    Text("Force Quit")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.red))
                } else {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(isHovering ? Color.red : Color.gray.opacity(0.6))
                }
            }
            .buttonStyle(PlainButtonStyle())
            .help(confirming ? "Click again to force quit \(app.name)" : "Force quit \(app.name)")
        }
        .frame(height: 20)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(isHovering ? 0.06 : 0))
        )
        .onHover { isHovering = $0 }
        .animation(.smooth(duration: 0.2), value: confirming)
    }

    /// First click arms the button, second click (within 3 s) force quits.
    private func tapQuit() {
        if confirming {
            resetTask?.cancel()
            confirming = false
            Task { _ = await stats.forceQuit(app) }
        } else {
            confirming = true
            resetTask?.cancel()
            resetTask = Task {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                await MainActor.run { confirming = false }
            }
        }
    }
}

/// Tiny line graph of recent values (0...1).
private struct Sparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { geo in
            Path { path in
                guard values.count > 1 else { return }
                let step = geo.size.width / CGFloat(SystemStatsManager.historyLength - 1)
                let offset = CGFloat(SystemStatsManager.historyLength - values.count) * step
                for (index, value) in values.enumerated() {
                    let point = CGPoint(
                        x: offset + CGFloat(index) * step,
                        y: geo.size.height * (1 - CGFloat(min(max(value, 0), 1)))
                    )
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
            .stroke(Color.green, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
    }
}
