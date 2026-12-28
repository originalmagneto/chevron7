// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Identity
import Chevron7Kit
import os

/// Brackets an engine call that makes the eID client ask for the BOK, so the
/// stores can be tested without moving the keyboard.
@MainActor
protocol MiddlewareInputHandoff: AnyObject {
    func begin()
    func end()
}

extension MiddlewareInputHandoff {
    /// Runs `body` inside `begin()`/`end()` when `applies`, ending on a throw too.
    func during<T>(_ applies: Bool, _ body: () async throws -> T) async rethrows -> T {
        guard applies else { return try await body() }
        begin()
        defer { end() }
        return try await body()
    }
}

/// Hands the keyboard to the eID client's BOK window while the engine waits for it.
///
/// The eID PKCS#11 module, running inside the signing engine, starts the eID
/// client's `VirtualKeyboard` process for the BOK. A process started that way is
/// not activated, so the keyboard stayed with Chevron7: in the Safari panel, and
/// in the main window with the PIN field still focused, where typing the BOK went
/// into that field (reported 2026-10-15). `begin` takes the keyboard away from
/// any text field here and activates each BOK window that appears, which the
/// system allows only while this app is the active one, so nothing may
/// deactivate the app before the engine runs.
@MainActor
final class EIDKeyboardHandoff: MiddlewareInputHandoff {
    /// The main window's stores share this one; the Safari panel owns its own.
    static let shared = EIDKeyboardHandoff(reclaimsActivation: true)

    /// Called on every poll with what the eID client shows, so a floating panel can keep itself beneath that window and in
    /// front of everything else otherwise (`EIDPanelPosition`). It goes by the window, not by
    /// the process: the eID client may stay the active app after its window has closed.
    var onEIDWindow: (@MainActor (EIDWindow) -> Void)?

    private let reclaimsActivation: Bool
    private var depth = 0
    private var poll: Task<Void, Never>?
    private let log = Logger(subsystem: ProductIdentity.bundleIdentifier, category: "eid-keyboard")

    /// - Parameter reclaimsActivation: whether `end` takes activation back from
    ///   an eID process still in front. The main window wants it; the Safari panel
    ///   hands activation to the browser on its own (`WebSigningFocusReturn`).
    init(reclaimsActivation: Bool) {
        self.reclaimsActivation = reclaimsActivation
    }

    /// Whether signing or reading certificates with this identity asks the eID
    /// client for the BOK instead of taking a PIN typed here.
    nonisolated static func applies(to identity: SigningIdentityInfo?) -> Bool {
        identity?.usesProtectedAuthenticationPath ?? false
    }

    /// The eID client's BOK window, by its executable. Both the name and the eID
    /// client's folder have to match, so no other `VirtualKeyboard` gets the keyboard.
    nonisolated static func isEIDKeyboard(executableURL: URL?) -> Bool {
        guard let executableURL else { return false }
        return executableURL.lastPathComponent == "VirtualKeyboard" && executableURL.path.contains("eID")
    }

    /// Any eID client process, the BOK window included.
    nonisolated static func isEIDClient(executableURL: URL?) -> Bool {
        guard let path = executableURL?.path else { return false }
        return path.contains("eID") || path.contains("VirtualKeyboard")
    }

    /// Whether `end` asks for activation back: only when Chevron7 lost it to the
    /// eID client, never when the person switched to another app meanwhile.
    nonisolated static func shouldReclaimActivation(isActive: Bool, frontmostExecutableURL: URL?) -> Bool {
        !isActive && isEIDClient(executableURL: frontmostExecutableURL)
    }

    func begin() {
        depth += 1
        guard depth == 1 else { return }
        // Keystrokes meant for the BOK must never land in the PIN field.
        NSApp.keyWindow?.makeFirstResponder(nil)
        poll?.cancel()
        log.notice("BOK handoff started, app active: \(NSApp.isActive, privacy: .public)")
        poll = Task { @MainActor [log, weak self] in
            var activated = Set<pid_t>()
            var reported = Set<pid_t>()
            var shown = Set<pid_t>()
            while !Task.isCancelled {
                if let onEIDWindow = self?.onEIDWindow {
                    // Before the BOK window is activated below, so nothing covers it.
                    onEIDWindow(Self.eidWindow(shown: &shown))
                }
                for app in NSWorkspace.shared.runningApplications {
                    // Diagnostics: every eID client process seen while the BOK is expected.
                    if Self.isEIDClient(executableURL: app.executableURL), !reported.contains(app.processIdentifier) {
                        reported.insert(app.processIdentifier)
                        log.notice("""
                            eID process pid=\(app.processIdentifier, privacy: .public) \
                            bundle=\(app.bundleIdentifier ?? "-", privacy: .public) \
                            path=\(app.executableURL?.path ?? "-", privacy: .public) \
                            policy=\(app.activationPolicy.rawValue, privacy: .public) active=\(app.isActive, privacy: .public)
                            """)
                    }
                    guard Self.isEIDKeyboard(executableURL: app.executableURL) else { continue }
                    guard !activated.contains(app.processIdentifier) else { continue }
                    activated.insert(app.processIdentifier)
                    NSApp.yieldActivation(to: app)
                    let accepted = app.activate(from: .current, options: [])
                    log.notice("""
                        BOK window activation pid=\(app.processIdentifier, privacy: .public) \
                        accepted=\(accepted, privacy: .public) app active=\(NSApp.isActive, privacy: .public)
                        """)
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func end() {
        guard depth > 0 else { return }
        depth -= 1
        guard depth == 0 else { return }
        poll?.cancel()
        poll = nil
        guard reclaimsActivation else { return }
        // Closing the BOK window normally hands activation back to this app; when
        // the eID client keeps it, ask for it back so the result shows with the keyboard.
        let frontmost = NSWorkspace.shared.frontmostApplication
        guard Self.shouldReclaimActivation(isActive: NSApp.isActive,
                                           frontmostExecutableURL: frontmost?.executableURL) else { return }
        NSApp.activate()
        log.notice("BOK handoff ended, activation asked back from pid=\(frontmost?.processIdentifier ?? 0, privacy: .public)")
    }

    /// Ends a handoff still running, whatever its depth (the Safari panel closing).
    func reset() {
        depth = 0
        poll?.cancel()
        poll = nil
    }

    /// The BOK window, or else a window of the eID client while that is the active app, such
    /// as its warning about the card.
    private static func eidWindow(shown: inout Set<pid_t>) -> EIDWindow {
        let apps = NSWorkspace.shared.runningApplications
        let keyboards = apps.filter { isEIDKeyboard(executableURL: $0.executableURL) }
        let active = NSWorkspace.shared.frontmostApplication.map { [$0] } ?? []
        let candidates = keyboards + active.filter { isEIDClient(executableURL: $0.executableURL) }
        guard !candidates.isEmpty else { return .none }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]] ?? []
        return eidWindow(in: windows, keyboards: keyboards.map(\.processIdentifier),
                         processes: candidates.map(\.processIdentifier), shown: &shown)
    }

    /// A BOK process that has not shown a window yet counts as an unseen one: it is about to
    /// open it, or its window is not recognised, and the panel must cover neither.
    /// - Parameter shown: the BOK processes whose window was seen before, kept between polls.
    nonisolated static func eidWindow(in windows: [[String: Any]], keyboards: [pid_t], processes: [pid_t],
                                      shown: inout Set<pid_t>) -> EIDWindow {
        shown.formUnion(keyboards.filter { eidWindowNumber(in: windows, processes: [$0]) != nil })
        if let number = eidWindowNumber(in: windows, processes: processes) { return .number(number) }
        return shown.isSuperset(of: keyboards) ? .none : .unseen
    }

    /// The first process's front window a person can see; menu bar items and one-pixel
    /// helper windows are not one.
    nonisolated static func eidWindowNumber(in windows: [[String: Any]], processes: [pid_t]) -> Int? {
        for pid in processes {
            let window = windows.first { window in
                guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                      let bounds = window[kCGWindowBounds as String] as? [String: Any],
                      let width = bounds["Width"] as? Double, let height = bounds["Height"] as? Double
                else { return false }
                return width > 60 && height > 60 && (window[kCGWindowAlpha as String] as? Double ?? 1) > 0
            }
            if let number = window?[kCGWindowNumber as String] as? Int { return number }
        }
        return nil
    }
}

/// What the eID client shows while it may ask for the BOK.
enum EIDWindow: Equatable {
    case none
    case number(Int)
    /// The BOK process runs, but its window is not on the list of windows.
    case unseen
}

/// Where a floating signing panel stands while the eID client may ask for the BOK.
///
/// It used to stay at the normal level for the whole signature, so the browser covered it as
/// soon as the BOK window closed and the person saw nothing of the seconds until the document
/// was signed (reported 2026-12-28). Now it leaves the front only for an eID window.
@MainActor
final class EIDPanelPosition {
    enum Step: Equatable {
        case none
        /// In front of every app.
        case raise
        /// Just beneath the eID window, at its level.
        case beneath(Int)
        /// At the normal level, without a window to stand beneath.
        case lower
    }

    /// Whether an eID window is on screen, for what the panel says meanwhile.
    var onEIDWindowOpen: (@MainActor (Bool) -> Void)?
    private(set) var isBeneath = false

    /// - Returns: what to do with the panel now. Beneath a window it is ordered on every
    ///   poll, because activating the BOK window may reorder the windows.
    nonisolated static func step(eidWindow: EIDWindow, isBeneath: Bool) -> Step {
        switch eidWindow {
        case .number(let number): .beneath(number)
        case .unseen: isBeneath ? .none : .lower
        case .none: isBeneath ? .raise : .none
        }
    }

    func update(_ panel: NSPanel?, eidWindow: EIDWindow) {
        guard let panel else { return }
        let step = Self.step(eidWindow: eidWindow, isBeneath: isBeneath)
        switch step {
        case .none:
            return
        case .raise:
            isBeneath = false
            panel.level = .floating
            panel.orderFrontRegardless()
        case .beneath(let window):
            if !isBeneath { panel.level = .normal }
            isBeneath = true
            panel.order(.below, relativeTo: window)
        case .lower:
            isBeneath = true
            panel.level = .normal
        }
        onEIDWindowOpen?(isBeneath)
    }

    func reset() {
        guard isBeneath else { return }
        isBeneath = false
        onEIDWindowOpen?(false)
    }
}
