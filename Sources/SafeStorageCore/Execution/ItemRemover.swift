import AppKit
import Foundation

/// Moves a single item out of the way. Abstracted so the executor can be tested without
/// putting anything in the user's real Trash.
public protocol ItemRemover: Sendable {
    /// Returns where the item ended up, so the move can be undone.
    func trash(_ url: URL) throws -> URL
    /// Whether what this remover does can be taken back. Drives what the report and the log say
    /// afterwards: "moved to the Trash" and "deleted" are not the same promise.
    var isPermanent: Bool { get }
}

extension ItemRemover {
    public var isPermanent: Bool { false }
}

/// The production remover. Uses the Trash rather than deleting, so every action stays
/// reversible — both through the app's own undo and through Finder's "Put Back".
///
/// Note this frees no space until the Trash is emptied. That is a deliberate trade and the
/// UI says so plainly rather than reporting bytes the user has not actually got back.
public struct TrashRemover: ItemRemover {

    public enum Failure: Error, Equatable {
        /// The volume has no Trash — network and read-only volumes.
        case trashUnavailable(String)
        case underlying(String)
    }

    public init() {}

    public func trash(_ url: URL) throws -> URL {
        var resultingURL: NSURL?
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
        } catch {
            throw Failure.underlying("\(url.path): \(error.localizedDescription)")
        }
        // Apple: the item may be renamed on its way into the Trash, so the returned URL is
        // the only reliable handle for putting it back.
        guard let resultingURL = resultingURL as URL? else {
            throw Failure.trashUnavailable(url.path)
        }
        return resultingURL
    }
}

/// Permanent deletion. Only ever reached through an explicit opt-in the user re-makes for every
/// single run — there is no setting that leaves it on.
///
/// Every guard the Trash path runs still runs here. The only difference is the last step, and
/// that step has no undo: not through this app, not through Finder's "Put Back".
public struct PermanentRemover: ItemRemover {

    public init() {}

    public var isPermanent: Bool { true }

    public func trash(_ url: URL) throws -> URL {
        try FileManager.default.removeItem(at: url)
        return url
    }
}
