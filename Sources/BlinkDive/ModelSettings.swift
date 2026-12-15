import AppKit
import DiveCore

@MainActor
final class ModelSettings: NSObject, NSTextFieldDelegate {
    private let defaults = UserDefaults.standard
    private let api = NSPopUpButton(frame: .zero, pullsDown: false)
    private let endpoint = NSTextField()
    private let model = NSTextField()
    private let key = NSSecureTextField()
    private let automatic = NSButton(checkboxWithTitle: "Plan unmatched requests without “Task”", target: nil, action: nil)

    private var selected: ModelAPI { ModelAPI.allCases[api.indexOfSelectedItem] }

    private static let preferenceKeys = [
        "PlannerModel", "PlannerAPI", "PlannerEndpoint", "PlannerPort",
        "PlannerRequiresKey", "PlanUnmatchedRequests"
    ]

    // Import once so disabling the planner also survives a relaunch.
    static func importPreviousSettings(into defaults: UserDefaults) {
        let marker = "ImportedPreviewSettings"
        guard !defaults.bool(forKey: marker) else { return }
        if preferenceKeys.allSatisfy({ defaults.object(forKey: $0) == nil }),
           let previous = defaults.persistentDomain(forName: "org.grounddive.app"),
           previous["PlannerModel"] is String {
            for key in preferenceKeys {
                if let value = previous[key] { defaults.set(value, forKey: key) }
            }
        }
        defaults.set(true, forKey: marker)
    }

    private static func savedEndpoint(_ defaults: UserDefaults) -> String {
        if let url = defaults.string(forKey: "PlannerEndpoint") { return url }
        let port = defaults.integer(forKey: "PlannerPort")
        guard (1...65535).contains(port) else { return ModelAPI.chat.defaultEndpoint }
        return "http://127.0.0.1:\(port)/v1/chat/completions"
    }

    static func restored() -> Planner? {
        let defaults = UserDefaults.standard
        importPreviousSettings(into: defaults)
        guard !defaults.bool(forKey: "PlannerRequiresKey"),
              let name = defaults.string(forKey: "PlannerModel"),
              let api = ModelAPI(rawValue: defaults.string(forKey: "PlannerAPI") ?? ModelAPI.chat.rawValue)
        else { return nil }
        return try? Planner(model: name, api: api, endpoint: savedEndpoint(defaults),
                            onTiming: Timings.network)
    }

    @objc private func changeAPI() {
        endpoint.stringValue = selected.defaultEndpoint
        resetAuthorization()
    }

    func controlTextDidChange(_ notification: Notification) {
        resetAuthorization()
    }

    private func resetAuthorization() {
        key.stringValue = ""
        automatic.state = .off
    }

    func show(for session: Session) {
        let alert = NSAlert()
        alert.messageText = "Model Settings"
        alert.informativeText = """
        The selected server receives your request and window labels when local matching fails. \
        Only Task commands use the server by default. Keys stay in memory until you quit.
        """
        api.addItems(withTitles: ModelAPI.allCases.map(\.title))
        if let saved = ModelAPI(rawValue: defaults.string(forKey: "PlannerAPI") ?? "") {
            api.selectItem(withTitle: saved.title)
        }
        api.target = self
        api.action = #selector(changeAPI)
        model.placeholderString = "Model ID"
        model.stringValue = defaults.string(forKey: "PlannerModel") ?? ""
        endpoint.stringValue = Self.savedEndpoint(defaults)
        endpoint.delegate = self
        key.placeholderString = defaults.bool(forKey: "PlannerRequiresKey") ? "Enter the key again to apply" : "Optional"
        automatic.state = defaults.bool(forKey: "PlanUnmatchedRequests") ? .on : .off
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Protocol"), api],
            [NSTextField(labelWithString: "Endpoint"), endpoint],
            [NSTextField(labelWithString: "Model"), model],
            [NSTextField(labelWithString: "API key"), key],
            [NSGridCell.emptyContentView, automatic]
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).width = 375
        grid.rowSpacing = 8
        grid.setFrameSize(grid.fittingSize)
        alert.accessoryView = grid
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Disable")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let name = model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let address = endpoint.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if defaults.bool(forKey: "PlannerRequiresKey"), address == Self.savedEndpoint(defaults),
               key.stringValue.isEmpty {
                session.stop("Re-enter your API key to apply changes, or disable the planner first.")
                return
            }
            do {
                let planner = try Planner(model: name, api: selected, endpoint: address,
                                          apiKey: key.stringValue, onTiming: Timings.network)
                defaults.set(name, forKey: "PlannerModel")
                defaults.set(selected.rawValue, forKey: "PlannerAPI")
                defaults.set(address, forKey: "PlannerEndpoint")
                defaults.set(!key.stringValue.isEmpty, forKey: "PlannerRequiresKey")
                defaults.set(automatic.state == .on, forKey: "PlanUnmatchedRequests")
                session.planner = planner
                session.stop("Ready to use \(name).")
            } catch {
                session.stop(error.localizedDescription)
            }
        case .alertThirdButtonReturn:
            for name in Self.preferenceKeys {
                defaults.removeObject(forKey: name)
            }
            session.planner = nil
            session.stop("Planner disabled.")
        default: break
        }
    }
}
