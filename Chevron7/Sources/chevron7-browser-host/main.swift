// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Security
import Chevron7Identity
import Chevron7WebBridge

// Chromium native messaging host for the Chevron7 browser extension (spike).
//
// Chrome, Edge, Brave and Arc start this executable for every
// `runtime.connectNative` port the extension opens, with the caller's origin as
// the first argument. It reads one length-prefixed JSON message from stdin,
// relays it to the app exactly as the Safari appex does (agent rendezvous,
// signed peer checks, one reply) and writes the reply to stdout, split into
// chunks when it exceeds Chrome's 1 MB limit. Then it exits.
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

/// The signing identity of the process that started this one, for the log.
/// Observed only in the spike: enforcing a list of browser teams is a decision
/// for the real feature (see the findings note).
func parentDescription() -> String {
    let parent = getppid()
    var code: SecCode?
    let attributes = [kSecGuestAttributePid: NSNumber(value: parent)] as CFDictionary
    guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else {
        return "pid \(parent), signature unreadable"
    }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
        return "pid \(parent), static code unreadable"
    }
    var information: CFDictionary?
    guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
          let dictionary = information as? [String: Any] else {
        return "pid \(parent), signing information unreadable"
    }
    let identifier = dictionary[kSecCodeInfoIdentifier as String] as? String ?? "?"
    let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String ?? "none"
    return "pid \(parent), \(identifier), team \(team)"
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
diagnose("started by \(parentDescription()) for \(origin.isEmpty ? "no origin" : origin)")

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
    message = try NativeMessagingFrame.decode(body)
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
