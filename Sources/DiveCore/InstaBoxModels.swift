import Foundation

public struct InstaBoxMachine: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var state: String
    public var template: String
    public var vcpus: String
    public var gpu: String

    public init(id: String, name: String, state: String, template: String = "", vcpus: String = "", gpu: String = "") {
        self.id = id
        self.name = name
        self.state = state
        self.template = template
        self.vcpus = vcpus
        self.gpu = gpu
    }

    public var isRunning: Bool {
        ["running", "ready", "started"].contains(state.lowercased())
    }

    public var displayName: String { name.isEmpty ? id : name }
}

public enum InstaBoxJSON {
    public static func machines(from data: Data) -> [InstaBoxMachine] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let rows: [[String: Any]]
        if let array = root as? [[String: Any]] {
            rows = array
        } else if let object = root as? [String: Any] {
            if let array = object["machines"] as? [[String: Any]] {
                rows = array
            } else if let array = object["data"] as? [[String: Any]] {
                rows = array
            } else if object["id"] != nil || object["name"] != nil {
                rows = [object]
            } else {
                rows = []
            }
        } else {
            rows = []
        }
        return rows.compactMap(machine(from:))
    }

    public static func machine(from object: [String: Any]) -> InstaBoxMachine? {
        let id = string(object["id"]) ?? string(object["machineId"]) ?? ""
        let name = string(object["name"]) ?? ""
        guard !id.isEmpty || !name.isEmpty else { return nil }
        let state = string(object["state"]) ?? string(object["status"]) ?? "unknown"
        let spec = object["spec"] as? [String: Any]
        let metadata = object["template"] as? [String: Any]
        let template = string(object["template"]) ?? string(metadata?["id"]) ?? string(spec?["template"]) ?? ""
        let vcpus = string(object["vcpus"]) ?? string(spec?["vcpus"]) ?? ""
        let gpu = string(object["gpu"]) ?? string(spec?["gpuType"]) ?? string(spec?["gpu"]) ?? ""
        return InstaBoxMachine(id: id.isEmpty ? name : id, name: name, state: state,
                               template: template, vcpus: vcpus, gpu: gpu)
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }
}
