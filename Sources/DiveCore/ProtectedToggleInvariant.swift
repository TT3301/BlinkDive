import Foundation

/// Ephemeral same-window native toggle invariant for "leave X unchanged".
/// Store only boolean readback, never raw field values or screen text.
/// A missing/ambiguous control is unknown, not evidence of preservation.
public struct ProtectedToggleInvariant:Sendable {
    private var baseline:[String:Bool]=[:]
    public init(){}
    public var hasBaseline:Bool {!baseline.isEmpty}
    public mutating func observe(scope:String,controls:[Planner.DesktopControlSummary],names:[String])->[String] {
        var changed=[String]()
        for name in names {
            let key=normalize(name)
            guard !key.isEmpty else{continue}
            let matches=controls.filter{$0.role=="AXCheckBox" && normalize($0.text)==key}
            guard matches.count==1,let selected=matches[0].selected else{continue}
            let scoped=scope+"|"+key
            if let prior=baseline[scoped] {
                if prior != selected {changed.append(name)}
            } else {baseline[scoped]=selected}
        }
        return changed
    }
}
