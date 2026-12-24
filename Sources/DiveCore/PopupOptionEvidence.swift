import Foundation

/// Exact accessible option matching. A caller must independently prove
/// each candidate belongs to the currently opened, user-named popup.
public enum PopupOptionEvidence {
    public struct Option:Sendable,Equatable {
        public let name:String
        public let enabled:Bool
        public let belongsToPopup:Bool
        public init(name:String,enabled:Bool,belongsToPopup:Bool) {
            self.name=name;self.enabled=enabled;self.belongsToPopup=belongsToPopup
        }
    }
    private static func key(_ text:String)->String {
        text.folding(options:[.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .trimmingCharacters(in:.whitespacesAndNewlines)
    }
    public static func matches(_ actual:String,_ requested:String)->Bool {
        !key(requested).isEmpty && key(actual)==key(requested)
    }
    public static func uniqueIndex(requested:String,options:[Option])->Int? {
        guard !key(requested).isEmpty else{return nil}
        let matches=options.indices.filter{
            options[$0].belongsToPopup && Self.matches(options[$0].name,requested)
        }
        // Disabled duplicates are still ambiguity, not evidence of intent.
        guard matches.count==1,let index=matches.first,options[index].enabled else{return nil}
        return index
    }
}
