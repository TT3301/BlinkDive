import Foundation

/// A reusable recipe for a narrow kind of job in one app, not a saved approval.
public enum LocalRoutineCommand: Equatable {
    case save(name: String, command: String)
    case run(String)
    case forget(String)
    case list
    case invalid

    public static func parse(_ input: String) -> Self? {
        let text = Intent.requestText(input)
        let lower = text.lowercased()
        if lower == "list routines" { return .list }
        if lower == "save routine" || lower.hasPrefix("save routine ") {
            guard let colon = text.firstIndex(of: ":"), colon >= text.index(text.startIndex, offsetBy: 13),
                  let name = name(String(text[text.index(text.startIndex, offsetBy: 13)..<colon])) else { return .invalid }
            return .save(name: name, command: String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
        }
        for prefix in ["run routine", "forget routine"] where lower == prefix || lower.hasPrefix(prefix + " ") {
            guard let value = name(String(text.dropFirst(prefix.count))) else { return .invalid }
            return prefix == "run routine" ? .run(value) : .forget(value)
        }
        return nil
    }

    private static func name(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard value.utf8.count <= 48,
              let match = value.range(of: #"^[A-Za-z0-9]+(?:[ -][A-Za-z0-9]+)*$"#, options: .regularExpression),
              match == value.startIndex..<value.endIndex else { return nil }
        return value
    }
}

public struct LocalRoutineStore {
    public struct Recipe: Codable, Equatable {
        public let name: String
        public let appID: String
        public let command: String
    }

    public enum Failure: LocalizedError, Equatable {
        case format, proof, app, missing, duplicate, full, storage
        public var errorDescription: String? {
            switch self {
            case .format: return "Use Save routine Name: Click … then verify …"
            case .proof: return "A routine must end with a new visible result to verify."
            case .app: return "Open the same app before running this routine."
            case .missing: return "Routine not found. Type List routines to see saved names."
            case .duplicate: return "That routine name already exists. Forget it before replacing it."
            case .full: return "There are already 24 routines. Forget one before saving another."
            case .storage: return "Could not read local routines."
            }
        }
    }

    private let defaults: UserDefaults
    private let key: String
    public init(defaults: UserDefaults = .standard, key: String = "BlinkDiveLocalRoutinesV1") {
        self.defaults = defaults
        self.key = key
    }

    private func keyFor(_ name: String) -> String {
        name.lowercased()
    }

    public func list() throws -> [Recipe] {
        guard let bytes = defaults.object(forKey: key) else { return [] }
        guard let data = bytes as? Data, data.count <= 65_536,
              let recipes = try? JSONDecoder().decode([Recipe].self, from: data),
              recipes.count <= 24 else { throw Failure.storage }
        return recipes
    }

    public func save(name: String, command: String, appID: String) throws {
        guard LocalRoutineCommand.parse("Run routine " + name) == .run(name),
              command.utf8.count <= 2_048,
              command.rangeOfCharacter(from: .controlCharacters) == nil,
              !TargetEvidence.requiresPrivateInput(command),
              let workflow = try? Workflow.parse(command) else { throw Failure.format }
        guard let evidence = workflow.evidence, !evidence.isEmpty else { throw Failure.proof }
        guard !appID.isEmpty, appID.utf8.count <= 255 else { throw Failure.app }
        let recipes = try list()
        guard !recipes.contains(where: { keyFor($0.name) == keyFor(name) }) else { throw Failure.duplicate }
        guard recipes.count < 24 else { throw Failure.full }
        try write(recipes + [Recipe(name: name, appID: appID, command: command)])
    }

    public func command(named name: String, in appID: String) throws -> String {
        let matches = try list().filter { keyFor($0.name) == keyFor(name) }
        guard matches.count == 1, let recipe = matches.first else { throw Failure.missing }
        guard !appID.isEmpty, appID == recipe.appID else { throw Failure.app }
        // A stored recipe is input, not authority; validate again on every run.
        guard recipe.command.utf8.count <= 2_048,
              recipe.command.rangeOfCharacter(from: .controlCharacters) == nil,
              !TargetEvidence.requiresPrivateInput(recipe.command),
              let plan = try? Workflow.parse(recipe.command), plan.evidence != nil else { throw Failure.storage }
        return recipe.command
    }

    public func forget(_ name: String) throws {
        let current = try list()
        let kept = current.filter { keyFor($0.name) != keyFor(name) }
        guard current.count != kept.count else { throw Failure.missing }
        try write(kept)
    }

    private func write(_ recipes: [Recipe]) throws {
        let data = try JSONEncoder().encode(recipes)
        guard data.count <= 65_536 else { throw Failure.storage }
        defaults.set(data, forKey: key)
    }
}
