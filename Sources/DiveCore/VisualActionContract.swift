import Foundation

/// A model receives only currently available action shapes. This constrains
/// syntax and live IDs, not correctness: the runtime still revalidates all
/// targets and independently checks postconditions.
public enum VisualActionContract {
    private static let nativeClick = Set(["AXButton","AXLink","AXRadioButton","AXCheckBox","AXMenuButton","AXPopUpButton","AXTab","AXTextField","AXTextArea","AXComboBox","AXMenuItem","AXSlider","AXDisclosureTriangle","AXRow","AXCell","AXOutline","AXTable","AXImage","AXIncrementor"])
    private static let editable = Set(["AXTextField","AXTextArea","AXComboBox"])
    public static func clickIDs(_ controls: [Planner.DesktopControlSummary]) -> [Int] {
        let native = controls.filter { $0.actionable != false && ($0.role.map(nativeClick.contains) ?? false) }.map(\.id)
        return Array(Set(native.isEmpty ? controls.filter { $0.role == nil && $0.actionable != false }.map(\.id) : native)).sorted()
    }
    public static func fillIDs(_ controls: [Planner.DesktopControlSummary]) -> [Int] {
        Array(Set(controls.filter { $0.actionable != false && $0.assignmentSatisfied != true && ($0.role.map(editable.contains) ?? false) }.map(\.id))).sorted()
    }
    public static func schema(controls: [Planner.DesktopControlSummary], visualOnly: Bool = false) -> [String: Any] {
        func shape(_ action: String, _ fields: [String: [String: Any]] = [:]) -> [String: Any] {
            var properties = fields
            properties["action"] = ["type":"string","const":action]
            return ["type":"object", "properties":properties, "required":["action"] + fields.keys.sorted(), "additionalProperties":false]
        }
        let string: [String:Any] = ["type":"string","minLength":1,"maxLength":1000]
        let coordinate: [String:Any] = ["type":"integer","minimum":1,"maximum":999]
        let bool: [String:Any] = ["type":"boolean"]
        let click = clickIDs(controls), fill = fillIDs(controls)
        let point = shape("click_point", ["x":coordinate,"y":coordinate])
        let ask = shape("ask", ["question":string])
        if visualOnly { return ["oneOf":[point,ask]] }
        var options: [[String:Any]] = [
            shape("reply",["text":string]), ask,
            shape("focus_window",["app":string]), shape("launch_app",["app":string]),
            shape("open_url",["url":string]), shape("type",["text":string,"submit":bool]),
            shape("shortcut",["keys":string]),
            shape("scroll",["direction":["type":"string","enum":["up","down"]],"amount":["type":"integer","minimum":1,"maximum":20]]),
            shape("wait",["ms":["type":"integer","minimum":150,"maximum":3000]]),
            shape("undo"), shape("done",["summary":string])
        ]
        if click.isEmpty { options.append(point) }
        else {
            options.append(shape("click",["id":["type":"integer","enum":click]]))
            options.append(shape("visual_target"))
        }
        if !fill.isEmpty { options.append(shape("fill",["id":["type":"integer","enum":fill],"text":string,"submit":bool])) }
        return ["oneOf":options]
    }
}
