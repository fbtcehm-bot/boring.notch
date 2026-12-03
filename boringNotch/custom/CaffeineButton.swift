//
//  CaffeineButton.swift
//  boringNotch
//
//  Header button: click toggles "keep awake", right-click picks a duration.
//

import SwiftUI

struct CaffeineButton: View {
    @ObservedObject var caffeine = CaffeineManager.shared

    var body: some View {
        Button(action: { caffeine.toggle() }) {
            Capsule()
                .fill(caffeine.isActive ? Color.orange.opacity(0.25) : .black)
                .frame(width: 30, height: 30)
                .overlay {
                    Image(systemName: caffeine.isActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .foregroundColor(caffeine.isActive ? .orange : .white)
                        .padding()
                        .imageScale(.medium)
                }
        }
        .buttonStyle(PlainButtonStyle())
        .help(caffeine.statusText)
        .contextMenu {
            Button("Keep awake for 1 hour") { caffeine.activate(for: 60 * 60) }
            Button("Keep awake for 3 hours") { caffeine.activate(for: 3 * 60 * 60) }
            Button("Keep awake until turned off") { caffeine.activate() }
            if caffeine.isActive {
                Divider()
                Button("Turn off") { caffeine.deactivate() }
            }
        }
    }
}
