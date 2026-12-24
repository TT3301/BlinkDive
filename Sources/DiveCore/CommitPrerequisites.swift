import Foundation

/// When the user explicitly requests a commit after named changes,
/// do not save the form while independent current-state evidence shows
/// a required assignment or toggle is still missing. This is a verifier,
/// not a task-specific answer or a generic planner.
public enum CommitPrerequisites {
    public enum Check:Equatable,Sendable {
        case notApplicable, verified, needsClick(Int), needsFill(Int,String), needsSelect(Int,String), unverified(String)
    }
    private struct Toggle { let name:String;let desired:Bool }
    private enum Requirement {case field(FieldAuthorization.Assignment),toggle(Toggle)}
    private static func clauses(_ raw:String)->[String] {
        let parts=UserClauseTokenizer.split(raw)
        return parts.map{$0.replacingOccurrences(of:#"(?i)^(?:and then|then|and)\s+"#,with:"",options:.regularExpression)}
    }
    private static func commitVerb(_ clause:String)->String? {
        guard let range=clause.range(of:#"(?i)^(?:click\s+)?(?:save|apply|submit|commit|finish|confirm)\b"#,options:.regularExpression) else{return nil}
        let text=String(clause[range]).lowercased()
        return text.hasPrefix("click ") ? String(text.dropFirst(6)) : text
    }
    public static func requiredFinalCommit(_ goal:String)->String? {
        let parts=clauses(goal)
        guard let i=parts.firstIndex(where:{commitVerb($0) != nil}),i>0,let verb=commitVerb(parts[i]),
              parts.dropFirst(i+1).allSatisfy({$0.range(of:#"(?i)^leave\b"#,options:.regularExpression) != nil}) else{return nil}
        return verb
    }
    public static func matchesCommitControl(_ title:String,verb:String)->Bool {
        title.lowercased().split(whereSeparator:{!$0.isLetter}).first.map(String.init)==verb
    }
    /// Only a new, precise native confirmation label is proof of a
    /// completed commit. A generic animation, unchanged old banner or
    /// "not saved" is not equivalent evidence.
    public static func confirms(verb:String,before:[String],after:[String])->Bool {
        let positives:[String]
        switch verb {
        case "save":positives=["Saved","Changes saved","Saved successfully","All changes saved"]
        case "apply":positives=["Applied","Changes applied","Applied successfully","Saved","Changes saved","Saved successfully"]
        case "submit":positives=["Submitted","Submission complete","Submitted successfully"]
        case "commit":positives=["Committed","Commit complete","Changes committed"]
        case "finish","confirm":positives=["Completed","Complete","Confirmed","Successfully completed"]
        default:return false
        }
        let keys=Set(positives.map(normalize))
        let old=Set(before.map(normalize))
        return after.filter{keys.contains(normalize($0)) && !old.contains(normalize($0))}.count==1
    }
    private static func toggle(_ clause:String,verifiedRow:String?)->Toggle? {
        if clause.range(of:#"(?i)\b(?:if|unless|except|don't|not|never|without|but|then|and|instead)\b"#,options:.regularExpression) != nil {return nil}
        var prefix=clause.range(of:#"(?i)^(?:turn off|disable|uncheck)\s+(?:the\s+)?"#,options:.regularExpression)
        var desired=false
        if prefix==nil {prefix=clause.range(of:#"(?i)^(?:turn on|enable|check)\s+(?:the\s+)?"#,options:.regularExpression);desired=true}
        if prefix==nil,verifiedRow != nil {prefix=clause.range(of:#"(?i)^mark it as\s+"#,options:.regularExpression);desired=true}
        guard let p=prefix else{return nil}
        let name=String(clause[p.upperBound...]).trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
        return name.isEmpty ? nil : Toggle(name:name,desired:desired)
    }
    public static func requestedToggleState(_ label:String,context:Planner.DesktopAgentContext)->Bool? {
        let matches=clauses(context.goal).compactMap{toggle($0,verifiedRow:context.verifiedRow)}.filter{normalize($0.name)==normalize(label)}
        let distinct=Set(matches.map(\.desired))
        return distinct.count==1 ? distinct.first : nil
    }
    /// A set-polarity command is not a request to toggle twice. Unknown
    /// current state cannot safely establish which way a click will move.
    public static func wouldRepeatOrGuessToggle(_ control:Planner.DesktopControlSummary,context:Planner.DesktopAgentContext)->Bool {
        guard control.role=="AXCheckBox",let wanted=requestedToggleState(control.text,context:context) else{return false}
        return control.selected==nil || control.selected==wanted
    }
    public static func check(action:String,id:Int?,keys:String?,submit:Bool,context:Planner.DesktopAgentContext)->Check {
        let parts=clauses(context.goal)
        guard let i=parts.firstIndex(where:{commitVerb($0) != nil}), i>0,
              let verb=commitVerb(parts[i]) else{return .notApplicable}
        // Do not infer a task's final commit if later clauses explicitly
        // request other mutations. A leave-unchanged constraint is not an action.
        guard parts.dropFirst(i+1).allSatisfy({$0.range(of:#"(?i)^leave\b"#,options:.regularExpression) != nil}) else{return .notApplicable}
        let commit:Bool
        if action=="click",let id,let control=context.controls.first(where:{$0.id==id}) {
            commit=matchesCommitControl(control.text,verb:verb)
        } else if action=="shortcut" {commit=keys.map{["cmd+s","command+s","cmds","commands","⌘s"].contains(normalize($0))}==true && verb=="save"}
        else if action=="fill" || action=="type" {commit=submit}
        else {commit=false}
        guard commit else{return .notApplicable}
        return evaluate(context:context,parts:parts,commitIndex:i,requireFullPlan:false)
    }
    /// Recovery only for completely understood user-authored prerequisites.
    /// Unknown clauses disable automatic continuation; no script or oracle
    /// is used to infer what the user did not explicitly request.
    public static func recovery(context:Planner.DesktopAgentContext)->Check {
        let parts=clauses(context.goal)
        guard !context.history.isEmpty,requiredFinalCommit(context.goal) != nil,
              let i=parts.firstIndex(where:{commitVerb($0) != nil}) else{return .notApplicable}
        return evaluate(context:context,parts:parts,commitIndex:i,requireFullPlan:true)
    }
    private static func evaluate(context:Planner.DesktopAgentContext,parts:[String],commitIndex i:Int,requireFullPlan:Bool)->Check {
        let before=parts.prefix(i).joined(separator:", ")
        let assignments=FieldAuthorization.assignments(before,windows:context.openWindows,verifiedRow:context.verifiedRow)
        let toggles=parts.prefix(i).enumerated().compactMap{ index,part in toggle(part,verifiedRow:context.verifiedRow).map{(index,$0)} }
        if before.range(of:#"(?i)\bits\s+"#,options:.regularExpression) != nil &&
           !assignments.contains(where:{$0.requiresReference}) {return .unverified("current editor scope")}
        let ordered:( [(Int,Requirement)] ) = assignments.map{($0.clauseIndex,.field($0))} + toggles.map{($0.0,.toggle($0.1))}
        guard !ordered.isEmpty else{return .notApplicable}
        if requireFullPlan {
            let indices=Set(ordered.map{$0.0})
            for (index,part) in parts.prefix(i).enumerated() where !indices.contains(index) {
                if part.range(of:#"(?i)^(?:leave|do not|don't|never|avoid)\b"#,options:.regularExpression) != nil {continue}
                if index==0,let title=WindowScopeAuthorization.requiredTitle(context.goal),
                   WindowScopeAuthorization.resolve(title:title,windows:context.openWindows)?.isFrontmost==true {continue}
                if index==0,let row=context.verifiedRow,RowReference.userNamed(entity:row,goal:context.goal) {continue}
                return .notApplicable
            }
        }
        // Preserve user-authored order; never jump past an unverified
        // earlier required assignment. Unknown is not proof of completion.
        for (_,requirement) in ordered.sorted(by:{$0.0<$1.0}) {
            switch requirement {
            case .field(let a):
                let candidates=context.controls.filter{normalize($0.text)==normalize(a.label) && $0.actionable != false &&
                    ["AXTextField","AXTextArea","AXComboBox","AXPopUpButton"].contains($0.role ?? "")}
                guard candidates.count==1,let c=candidates.first else{return .unverified(a.label)}
                if c.assignmentSatisfied==true {continue}
                if c.assignmentSatisfied==false {
                    if c.role=="AXPopUpButton" {return .needsSelect(c.id,a.value)}
                    if ["AXTextField","AXTextArea","AXComboBox"].contains(c.role ?? "") {return .needsFill(c.id,a.value)}
                }
                return .unverified(a.label)
            case .toggle(let t):
                let candidates=context.controls.filter{normalize($0.text)==normalize(t.name) && $0.actionable != false && $0.role=="AXCheckBox"}
                guard candidates.count==1,let c=candidates.first,let current=c.selected else{return .unverified(t.name)}
                if current != t.desired {return .needsClick(c.id)}
            }
        }
        return .verified
    }
}
