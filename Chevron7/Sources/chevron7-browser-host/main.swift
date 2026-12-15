// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Security
import Chevron7Identity
import Chevron7WebBridge

// Chromium native messaging host for the Chevron7 browser extension.
//
// Chrome, Edge, Brave, Arc and Vivaldi start this executable for every
// `runtime.connectNative` port the extension opens, with the caller's origin as
// the first argument. It relays only when its parent process is signed as one of
// those browsers (`ChromiumParentCheck`), so another local program cannot drive
// it. It reads one length-prefixed JSON message from stdin, writes the browser
// into a signing request, relays it to the app exactly as the Safari appex does
// (agent rendezvous, signed peer checks, one reply) and writes the reply to
// stdout, split into chunks when it exceeds Chrome's 1 MB limit. Then it exits.
//
// It never repeats a request and never sees a PIN: the app asks for
// confirmation and the card or eID client asks for the PIN in their own windows.
// stdout carries frames only; diagnostics go to stderr, which Chrome keeps in
// its own log.

func diagnose(_ text: String) {
    FileHandle.standardError.write(Data("chevron7-browser-host: \(text)\n".utf8))
}

func writeFrames(_ reply: [String: Any]) {
    do {
        for frame in try NativeMessagingFrame.frames(for: reply) {
            FileHandle.standardOutput.write(frame)
        }
    } catch {
        diagnose("reply could not be encoded: \(error)")
        // An unencodable reply still answers once, so the page is not left waiting.
        if let fallback = try? NativeMessagingFrame.frames(for: ["ok": false, "error": "Odpoveď aplikácie Chevron7 sa nepodarilo odoslať."]) {
            fallback.forEach { FileHandle.standardOutput.write($0) }
        }
    }
}

/// The signature of a running process, or of this one when `pid` is nil.
func signature(ofProcess pid: pid_t?) -> (code: SecCode, signature: ChromiumParentCheck.Signature)? {
    var code: SecCode?
    if let pid {
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess else { return nil }
    } else {
        guard SecCodeCopySelf([], &code) == errSecSuccess else { return nil }
    }
    guard let code else { return nil }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
    var information: CFDictionary?
    guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
          let dictionary = information as? [String: Any] else { return nil }
    return (code, ChromiumParentCheck.Signature(identifier: dictionary[kSecCodeInfoIdentifier as String] as? String,
                                                teamIdentifier: dictionary[kSecCodeInfoTeamIdentifier as String] as? String))
}

/// The browser that started this host, or nil when the parent is not one this
/// host may serve. The signing information only proposes a browser; the running
/// parent must then satisfy that browser's code requirement, which checks the
/// certificate chain to Apple and the team in it.
func verifiedParentBrowser() -> (browser: ChromiumBrowser?, description: String) {
    let pid = getppid()
    guard let parent = signature(ofProcess: pid) else { return (nil, "pid \(pid), signature unreadable") }
    // An unreadable own signature must not pass for a development build, which
    // would accept an ad hoc parent.
    guard let own = signature(ofProcess: nil)?.signature else { return (nil, "own signature unreadable") }
    let description = "pid \(pid), \(parent.signature.identifier ?? "?"), team \(parent.signature.teamIdentifier ?? "none")"
    guard let browser = ChromiumParentCheck.browser(parent: parent.signature, hostTeamIdentifier: own.teamIdentifier),
          let identifier = parent.signature.identifier else {
        return (nil, description)
    }
    guard let text = ChromiumParentCheck.requirement(for: browser, identifier: identifier) else {
        // Chrome for Testing, accepted only by a host without a team.
        return (browser, description)
    }
    var requirement: SecRequirement?
    guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement,
          SecCodeCheckValidity(parent.code, [], requirement) == errSecSuccess else {
        return (nil, description + ", requirement not met")
    }
    return (browser, description)
}

/// Reads exactly `count` bytes from stdin, or fewer at end of input.
func readStandardInput(count: Int) -> Data {
    var data = Data()
    while data.count < count {
        let chunk = FileHandle.standardInput.readData(ofLength: count - data.count)
        if chunk.isEmpty { break }
        data.append(chunk)
    }
    return data
}

// Chrome passes `chrome-extension://<id>/` first (and `--parent-window=` on Windows).
let origin = CommandLine.arguments.dropFirst().first ?? ""
let allowedOrigins = Set(ProductIdentity.chromiumExtensionIDs.map { "chrome-extension://\($0)/" })
let parent = verifiedParentBrowser()
diagnose("started by \(parent.description) for \(origin.isEmpty ? "no origin" : origin)")

// Any local program could start this host and speak for a made-up page. The app's
// panel still guards every signature, but only a browser may ask for one.
guard let browser = parent.browser else {
    diagnose("refused: not started by a known browser")
    writeFrames(["ok": false, "error": "Hostiteľa Chevron7 môže spustiť iba prehliadač Chrome, Edge, Brave, Arc alebo Vivaldi."])
    exit(3)
}
diagnose("browser \(browser.rawValue)")

// Chrome already enforces allowed_origins from the host manifest, but that file is
// in a folder the user (and anything running as the user) can write.
guard allowedOrigins.contains(origin) else {
    diagnose("refused origin \(origin)")
    writeFrames(["ok": false, "error": "Toto rozšírenie nemá prístup k aplikácii Chevron7."])
    exit(2)
}

let message: [String: Any]
do {
    let length = try NativeMessagingFrame.length(fromHeader: readStandardInput(count: 4))
    let body = readStandardInput(count: length)
    guard body.count == length else { throw NativeMessagingFrame.FrameError.truncatedBody }
    message = ChromiumParentCheck.message(try NativeMessagingFrame.decode(body), naming: browser)
} catch {
    diagnose("unreadable message: \(error)")
    writeFrames(["ok": false, "error": "Správa z rozšírenia sa nedala prečítať."])
    exit(2)
}

final class ReplyBox: @unchecked Sendable {
    var reply: [String: Any] = WebBridgeRelay.unavailableReply
}
let box = ReplyBox()
let done = DispatchSemaphore(value: 0)
WebBridgeRelay.forward(message: message) { payload in
    box.reply = payload.value
    done.signal()
}
// No timeout of our own: a "sign" request waits for the person. Chrome ends the
// process when the extension disconnects the port.
done.wait()
writeFrames(box.reply)
exit(0)
