import Foundation

@MainActor
final class ProviderKeys {
    enum State: Equatable {
        case none, editing, verifying
        case saved(String)
        case refused(String)
        case unreachable(String)
        case unreadable(String)
    }

    private let environment: AppEnvironment
    private var editing: Set<Provider> = []
    private var outcomes: [Provider: State] = [:]
    private(set) var verifications: [Provider: Task<Void, Never>] = [:]
    private(set) var failedRemovals: [Provider: String] = [:]
    private(set) var rejections: [Provider: Int] = [:]
    var drafts: [Provider: String] = [:]
    var changed: ((Provider) -> Void)?
    var updated: (() -> Void)?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    func key(_ provider: Provider) throws -> String? {
        guard let key = try environment.keys.read(provider), !key.isEmpty else { return nil }
        return key
    }

    func hasKey(_ provider: Provider) -> Bool { ((try? key(provider)) ?? nil) != nil }

    var saved: [Provider] { Provider.allCases.filter(hasKey) }

    func state(_ provider: Provider) -> State {
        if verifications[provider] != nil { return .verifying }
        if rejections[provider] != nil, editing.contains(provider) { return outcomes[provider] ?? .editing }
        do {
            if let key = try key(provider) { return .saved(provider.mask(key)) }
        } catch {
            return .unreadable(error.localizedDescription)
        }
        if let outcome = outcomes[provider] { return outcome }
        return editing.contains(provider) ? .editing : .none
    }

    func edit(_ provider: Provider) {
        editing.insert(provider)
        updated?()
    }

    func stopEditing(_ provider: Provider) {
        guard verifications[provider] == nil else { return }
        editing.remove(provider)
        outcomes[provider] = nil
        drafts[provider] = nil
        updated?()
    }

    func submit(_ provider: Provider) {
        let key = (drafts[provider] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, verifications[provider] == nil else { return }
        outcomes[provider] = nil
        verifications[provider] = Task { [weak self, environment] in
            let check = await environment.verify(provider, key)
            guard !Task.isCancelled, let self else { return }
            verifications[provider] = nil
            switch check {
            case .valid:
                do {
                    try environment.keys.save(key, for: provider)
                    drafts[provider] = nil
                    editing.remove(provider)
                    rejections[provider] = nil
                    changed?(provider)
                } catch {
                    outcomes[provider] = .refused(Self.hide(key, in: error.localizedDescription))
                }
            case let .refused(reason):
                outcomes[provider] = .refused(Self.hide(key, in: reason))
            case let .unreachable(reason):
                outcomes[provider] = .unreachable("\(provider.name) is unreachable: \(Self.hide(key, in: reason))")
            }
            updated?()
        }
        updated?()
    }

    func remove(_ provider: Provider) {
        verifications.removeValue(forKey: provider)?.cancel()
        drafts[provider] = nil
        editing.remove(provider)
        do {
            try environment.keys.remove(provider)
            outcomes[provider] = nil
            failedRemovals[provider] = nil
            rejections[provider] = nil
        } catch {
            failedRemovals[provider] = error.localizedDescription
        }
        changed?(provider)
        updated?()
    }

    func reject(_ provider: Provider, status: Int) {
        rejections[provider] = status
        updated?()
    }

    func rejection(_ provider: Provider) -> String? {
        rejections[provider].map { "\(provider.name) refused the key: \($0)." }
    }

    func cancelEditing() {
        for task in verifications.values { task.cancel() }
        verifications = [:]
        editing = []
        outcomes = [:]
        drafts = [:]
        failedRemovals = [:]
    }

    private static func hide(_ key: String, in text: String) -> String {
        text.replacingOccurrences(of: key, with: "[key]")
    }
}
