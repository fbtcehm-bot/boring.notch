//
//  SystemStatsView.swift
//  boringNotch
//
//  Notch tab with live CPU, memory, disk and network usage.
//

import SwiftUI

struct SystemStatsView: View {
    @ObservedObject var stats = SystemStatsManager.shared

    var body: some View {
        HStack(spacing: 10) {
            StatCard(title: "CPU", value: stats.cpuUsage, detail: percent(stats.cpuUsage)) {
                Sparkline(values: stats.cpuHistory)
            }
            StatCard(title: "Memory", value: stats.memoryUsage,
                     detail: "\(bytes(stats.memoryUsed)) of \(bytes(stats.memoryTotal))") { EmptyView() }
            StatCard(title: "Disk", value: stats.diskUsage,
                     detail: "\(bytes(UInt64(max(0, stats.diskTotal - stats.diskUsed)))) free") { EmptyView() }
            NetworkCard(download: stats.downloadRate, upload: stats.uploadRate)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 4)
        .onAppear { stats.start() }
        .onDisappear { stats.stop() }
    }

    private func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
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

private struct StatCard<Extra: View>: View {
    let title: String
    let value: Double
    let detail: String
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.1), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: max(0.001, min(value, 1)))
                    .stroke(usageColor(value), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.smooth(duration: 0.6), value: value)
                Text("\(Int((value * 100).rounded()))%")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            .frame(width: 54, height: 54)

            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Text(detail)
                .font(.system(size: 10, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.gray)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.05))
                extra()
                    .frame(height: 28)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                    .opacity(0.35)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
        )
    }
}

private struct NetworkCard: View {
    let download: Double
    let upload: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Network")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            row(icon: "arrow.down", color: .blue, rate: download)
            row(icon: "arrow.up", color: .orange, rate: upload)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.05)))
    }

    private func row(icon: String, color: Color, rate: Double) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(color)
            Text(ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file) + "/s")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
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
                    index == 0 ? path.move(to: point) : path.addLine(to: point)
                }
            }
            .stroke(Color.green, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
    }
}
