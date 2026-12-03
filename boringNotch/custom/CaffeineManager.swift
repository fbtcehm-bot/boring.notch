//
//  CaffeineManager.swift
//  boringNotch
//
//  Keeps the Mac (and its display) awake, like `caffeinate -d`.
//

import Combine
import Foundation
import IOKit.pwr_mgt

@MainActor
final class CaffeineManager: ObservableObject {
    static let shared = CaffeineManager()

    /// True while the Mac is being kept awake.
    @Published private(set) var isActive: Bool = false
    /// When the keep-awake session ends; nil means "until turned off".
    @Published private(set) var endDate: Date?

    private var assertionID: IOPMAssertionID = 0
    private var timer: Timer?

    private init() {}

    /// Starts keeping the Mac awake. `duration` nil means indefinitely.
    func activate(for duration: TimeInterval? = nil) {
        if !isActive {
            var id: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Boring Notch: keep Mac awake" as CFString,
                &id
            )
            guard result == kIOReturnSuccess else {
                NSLog("❌ CaffeineManager: failed to create power assertion (\(result))")
                return
            }
            assertionID = id
            isActive = true
        }

        timer?.invalidate()
        timer = nil
        if let duration {
            endDate = Date().addingTimeInterval(duration)
            timer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.deactivate() }
            }
        } else {
            endDate = nil
        }
    }

    func deactivate() {
        timer?.invalidate()
        timer = nil
        endDate = nil
        if isActive {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
            isActive = false
        }
    }

    func toggle() {
        isActive ? deactivate() : activate()
    }

    /// Short human-readable status, e.g. "Keeping awake until 18:30".
    var statusText: String {
        guard isActive else { return "Keep Mac awake" }
        if let endDate {
            return "Keeping awake until \(endDate.formatted(date: .omitted, time: .shortened))"
        }
        return "Keeping awake until turned off"
    }
}
