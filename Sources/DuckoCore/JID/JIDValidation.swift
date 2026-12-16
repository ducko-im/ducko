import DuckoXMPP
import Foundation

/// Pure JID validation for text-field entry, wrapping `BareJID.parse` so DuckoUI
/// can gate JID input without naming `BareJID` (which DuckoCore does not re-export).
public enum JIDValidation {
    /// Whether a string is a syntactically valid bare JID that addresses a user or
    /// room (`localPart@domainPart`).
    ///
    /// The input must already be trimmed by the caller; this helper does not trim.
    /// A resource part (`/…`) is rejected, since a bare JID cannot carry one, as is a
    /// domain-only JID such as `example.com` (valid for a server/service, but not a
    /// chat target, contact, invitee, or room).
    public static func isValidUserOrRoomJID(_ jidString: String) -> Bool {
        BareJID.parse(jidString)?.localPart != nil
    }

    /// The normalized form of a bare JID, as Ducko stores it, with surrounding whitespace trimmed, or nil when the
    /// string is not a valid bare JID. Two addresses that differ only in case or Unicode form normalize to the same
    /// string.
    public static func normalizedBareJID(_ jidString: String) -> String? {
        BareJID.parse(jidString.trimmingCharacters(in: .whitespacesAndNewlines))?.description
    }
}
