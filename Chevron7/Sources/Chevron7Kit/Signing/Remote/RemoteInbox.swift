// SPDX-License-Identifier: EUPL-1.2
import Foundation

/// The received links until both halves of one invitation are here. They may arrive minutes apart and
/// in either order. Memory only, and nothing here connects.
public struct RemoteInbox: Sendable, RemoteRedacted {
    public enum Problem: Error, Equatable { case unreadable, expired, otherInvitation }

    /// The half that still waits for its counterpart.
    public private(set) var part: RemotePart?
    public private(set) var ticket: RemoteTicket?
    public var expires: Date? { ticket?.expires ?? part?.expires }

    public init() {}

    /// The newest link wins. An old half never blocks a new invitation.
    public mutating func add(_ url: URL, now: Date = Date()) throws(Problem) {
        let new: RemotePart
        do { new = try RemotePart(url, now: now) }
        catch RemoteProblem.expired { throw .expired }
        catch { throw .unreadable }
        // Opening a link of the complete invitation again changes nothing.
        if let ticket, ticket.owns(new) { return }
        ticket = nil
        guard let held = part, held.expires > now, held.isMail != new.isMail else {
            part = new
            return
        }
        do {
            ticket = try RemoteTicket(held, new, now: now)
            part = nil
        } catch RemoteProblem.mismatch {
            part = new
            throw .otherInvitation
        } catch {
            part = nil
            throw .unreadable
        }
    }
}
