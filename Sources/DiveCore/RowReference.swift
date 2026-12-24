import Foundation

/// A row reference is evidence from an explicit user request plus a
/// uniquely identified live row and a subsequent verified editor heading.
/// The model cannot declare or override this binding.
public enum RowReference {
    private static func words(_ s:String)->[String] {
        s.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .split{ !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    private static func contains(_ text:String,_ phrase:String)->Bool {
        let a=words(text),b=words(phrase)
        guard !b.isEmpty,b.count<=a.count else{return false}
        return (0...(a.count-b.count)).contains{Array(a[$0..<($0+b.count)])==b}
    }
    public static func proposedEntity(goal:String, id:Int, controls:[Planner.DesktopControlSummary])->String? {
        guard let first=ExplicitActionGuard.firstPositiveClause(goal),
              let control=controls.first(where:{$0.id==id}),control.actionable != false,
              let verb=words(control.text).first,words(control.text).count==1,
              ["edit","open","inspect","view","configure"].contains(verb),
              words(first).first==verb else{return nil}
        let matches=(control.nearby ?? []).filter{$0.count>=3 && normalize($0) != normalize(control.text) && contains(first,$0)}
        let distinct=Dictionary(grouping:matches,by:normalize)
        guard distinct.count==1,let entity=matches.first else{return nil}
        // Another action with that same entity makes the binding ambiguous.
        guard !controls.contains(where:{ other in
            other.id != id && other.actionable != false && normalize(other.text)==normalize(control.text) &&
            (other.nearby ?? []).contains{normalize($0)==normalize(entity)}
        }) else{return nil}
        return entity
    }
    public static func confirms(entity:String,windowTitle:String,headingTexts:[String])->Bool {
        let key=normalize(entity)
        guard !key.isEmpty else{return false}
        // Plain row text is not an editor header. Require a unique exact
        // editor/inspector label, or an exact window title naming the entity.
        let titles=[entity,"Edit "+entity,"Editing "+entity,"Details for "+entity,"Inspect "+entity].map(normalize)
        if titles.contains(normalize(windowTitle)) {return true}
        let headings=["Edit "+entity,"Editing "+entity,"Details for "+entity,"Inspect "+entity].map(normalize)
        return headingTexts.filter{headings.contains(normalize($0))}.count==1
    }
    public static func userNamed(entity:String,goal:String)->Bool {
        guard let first=ExplicitActionGuard.firstPositiveClause(goal),
              let verb=words(first).first,["edit","open","inspect","view","configure"].contains(verb) else{return false}
        return contains(first,entity)
    }
}
