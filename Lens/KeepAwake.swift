import Foundation
import IOKit.pwr_mgt

@MainActor
final class KeepAwake {
    private var assertion: IOPMAssertionID?
    private var deadline: ContinuousClock.Instant?
    private var expiry: Task<Void, Never>?
    private var displaySleepTask: Task<Void, Never>?
    private var displaySleepRequest: Process?
    private(set) var displaySleepSeconds: Int?
    private(set) var keepsDisplayOn = false
    private(set) var errorMessage: String?
    var onChange: (() -> Void)?

    var active: Bool { assertion != nil }

    var remaining: TimeInterval? {
        guard let deadline else { return nil }
        let parts = ContinuousClock.now.duration(to: deadline).components
        return max(0, Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
    }

    deinit {
        expiry?.cancel()
        displaySleepTask?.cancel()
        if let assertion { IOPMAssertionRelease(assertion) }
    }

    func start(seconds: TimeInterval?) {
        guard !active else { return }
        if let seconds, seconds <= 0 { return }
        guard installAssertion(displayOn: keepsDisplayOn, timeout: seconds) else { return }
        if let seconds {
            let end = ContinuousClock.now.advanced(by: .seconds(seconds))
            deadline = end
            expiry = Task { [weak self] in
                do { try await Task.sleep(until: end, clock: .continuous) }
                catch { return }
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        }
        scheduleDisplaySleep()
        onChange?()
    }

    func setDisplayOn(_ enabled: Bool) {
        guard enabled != keepsDisplayOn else { return }
        if active {
            let timeout = remaining
            if timeout == 0 {
                stop()
                return
            }
            guard installAssertion(displayOn: enabled, timeout: timeout) else { return }
        }
        keepsDisplayOn = enabled
        scheduleDisplaySleep()
        onChange?()
    }

    func stop() {
        cancelDisplaySleep()
        guard let assertion else { return }
        guard release(assertion) else {
            reportError("Couldn’t stop Keep Awake. Try again.")
            return
        }
        self.assertion = nil
        expiry?.cancel()
        expiry = nil
        deadline = nil
        errorMessage = nil
        onChange?()
    }

    private func cancelDisplaySleep() {
        displaySleepTask?.cancel()
        displaySleepTask = nil
        displaySleepSeconds = nil
        displaySleepRequest = nil
    }

    // Arm once per start or switch to Off. Opening the panel or waking the
    // screen must never restart the countdown.
    private func scheduleDisplaySleep() {
        cancelDisplaySleep()
        guard active, !keepsDisplayOn else { return }
        let start = ContinuousClock.now
        displaySleepSeconds = 3
        displaySleepTask = Task { [weak self] in
            for second in 1...3 {
                let tick = start.advanced(by: .seconds(second))
                do { try await Task.sleep(until: tick, clock: .continuous) }
                catch { return }
                guard let self, !Task.isCancelled, self.active, !self.keepsDisplayOn else { return }
                if second < 3 {
                    self.displaySleepSeconds = 3 - second
                } else {
                    self.displaySleepSeconds = nil
                    self.displaySleepTask = nil
                    if let deadline = self.deadline, deadline <= .now { return }
                    self.sleepDisplay()
                }
                self.onChange?()
            }
        }
    }

    private func sleepDisplay() {
        let request = Process()
        request.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        request.arguments = ["displaysleepnow"]
        request.terminationHandler = { [weak self] process in
            Task { @MainActor in
                guard let self, self.displaySleepRequest === process else { return }
                self.displaySleepRequest = nil
                if process.terminationStatus != 0 {
                    self.reportError("Couldn’t put the display to sleep.")
                }
            }
        }
        displaySleepRequest = request
        do {
            try request.run()
        } catch {
            displaySleepRequest = nil
            reportError("Couldn’t put the display to sleep.")
        }
    }

    private func installAssertion(displayOn: Bool, timeout: TimeInterval?) -> Bool {
        // A display assertion also prevents idle system sleep. Acquire the new
        // assertion before releasing the old one so switching modes is seamless.
        let kind = displayOn ? kIOPMAssertPreventUserIdleDisplaySleep : kIOPMAssertPreventUserIdleSystemSleep
        var newID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithDescription(
            kind as CFString, "Lens Keep Awake" as CFString, nil, nil, nil,
            timeout ?? 0, kIOPMAssertionTimeoutActionTurnOff as CFString, &newID
        )
        guard result == kIOReturnSuccess else {
            reportError("macOS couldn’t enable this sleep setting.")
            return false
        }
        if let assertion, !release(assertion) {
            IOPMAssertionRelease(newID)
            reportError("Couldn’t change the display setting.")
            return false
        }
        assertion = newID
        errorMessage = nil
        return true
    }

    private func release(_ id: IOPMAssertionID) -> Bool {
        let result = IOPMAssertionRelease(id)
        return result == kIOReturnSuccess || result == kIOReturnNotFound
    }

    private func reportError(_ message: String) {
        errorMessage = message
        onChange?()
    }
}
