import Foundation
import Testing
@testable import DiveCore

@Suite struct AgentObservationTests {
    @Test func prioritizesUsableControlsOverDenseText() {
        let labels = (0..<125).map { Label("Reading \($0)", CGRect(x: 5, y: $0 * 10, width: 80, height: 9), isStaticText: true) }
        let button = Label("Apply", CGRect(x: 200, y: 50, width: 40, height: 20), actionRole: "AXButton")
        let editor = Label("Name", CGRect(x: 200, y: 90, width: 80, height: 20), actionRole: "AXTextField", semanticRole: "AXTextField")
        let result = AgentObservation.prioritized(labels + [button, editor], limit: 12)
        #expect(result.count == 12)
        #expect(result[0] == button)
        #expect(result[1] == editor)
    }
    @Test func sameNamedControlsRequireStableUniqueLocation() {
        let a = Label("Open", CGRect(x: 20, y: 40, width: 60, height: 24), actionRole: "AXButton")
        let b = Label("Open", CGRect(x: 220, y: 40, width: 60, height: 24), actionRole: "AXButton")
        #expect(AgentObservation.revalidate(a, candidates: [b, a]) == a)
        #expect(AgentObservation.revalidate(a, candidates: [b]) == nil)
        #expect(AgentObservation.revalidate(a, candidates: [a, a]) == nil)
        #expect(AgentObservation.actionKey(a, windowID: 12) != AgentObservation.actionKey(b, windowID: 12))
        #expect(AgentObservation.actionKey(a, windowID: 12) != AgentObservation.actionKey(a, windowID: 13))
    }
    @Test func roleAndSelectionChangesInvalidateTarget() {
        let rect = CGRect(x: 30, y: 60, width: 50, height: 20)
        let a = Label("Choice", rect, actionRole: "AXCheckBox", isChecked: false)
        let changed = Label("Choice", rect, actionRole: "AXCheckBox", isChecked: true)
        let changedRole = Label("Choice", rect, actionRole: "AXButton")
        #expect(AgentObservation.revalidate(a, candidates: [changed]) == nil)
        #expect(AgentObservation.revalidate(a, candidates: [changedRole]) == nil)
    }
}
