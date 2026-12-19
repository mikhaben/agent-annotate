import Foundation

extension AnnotateApp {
    static let transformationsDefaultsKey = "transformations"

    static let unreadableTransformations = "The saved transformations could not be read."

    var transformations: [Transformation] {
        guard let data = environment.defaults.data(forKey: Self.transformationsDefaultsKey) else { return [] }
        return (try? JSONDecoder().decode([Transformation].self, from: data)) ?? []
    }

    var transformationsUnreadable: Bool {
        guard environment.defaults.object(forKey: Self.transformationsDefaultsKey) != nil else { return false }
        guard let data = environment.defaults.data(forKey: Self.transformationsDefaultsKey) else { return true }
        return (try? JSONDecoder().decode([Transformation].self, from: data)) == nil
    }

    func deleteAllTransformations() {
        environment.defaults.removeObject(forKey: Self.transformationsDefaultsKey)
        settings?.refresh()
        updateSession()
    }

    func setTransformations(_ list: [Transformation]) {
        if let data = try? JSONEncoder().encode(list) {
            environment.defaults.set(data, forKey: Self.transformationsDefaultsKey)
        }
        settings?.refresh()
        updateSession()
    }

    var textProviders: [Provider] { keys.saved.filter(\.writesText) }

    func transformProblem(_ step: Transformation) -> String? {
        guard let provider = step.provider else { return "Unknown provider" }
        guard keys.hasKey(provider) else { return "Key removed" }
        return step.modelName == nil ? "Unknown model" : nil
    }

    func isRunnable(_ step: Transformation) -> Bool { transformProblem(step) == nil }

    var offersTransformations: Bool { transformationsUnreadable || !transformations.isEmpty }

    private var transformationsBlocked: String? {
        transformationsUnreadable ? "\(Self.unreadableTransformations) Delete them in Settings → Transformations." : nil
    }

    func transformerWithCurrentSettings() -> NoteTransformer {
        let steps = transformations
        let blocked = transformationsBlocked
        let saved = Dictionary(uniqueKeysWithValues: Set(steps.compactMap(\.provider)).map { provider in
            (provider, Result { try keys.key(provider) })
        })
        let transformer = NoteTransformer(steps: { steps }, key: { try saved[$0]?.get() }, send: environment.sendText)
        transformer.blocked = { blocked }
        return transformer
    }

    func makeTransformer() -> NoteTransformer {
        let transformer = NoteTransformer(steps: { [weak self] in self?.transformations ?? [] },
                                          key: { [weak self] provider in try self?.keys.key(provider) },
                                          send: environment.sendText)
        transformer.changed = { [weak self] in self?.updateSession() }
        transformer.blocked = { [weak self] in self?.transformationsBlocked }
        return transformer
    }

    var notesOutcome: NoteTransformer.Outcome { transformer.outcome(for: session?.spokenNotes) }

    var transformFailure: String? {
        if case let .failed(reason) = notesOutcome { return reason }
        return nil
    }

    func transformedNotes(_ notes: String) -> String? {
        if case let .done(text) = transformer.outcome(for: notes) { return text }
        return nil
    }

    func transformNotes() -> Bool {
        guard voice?.isPending != true, let notes = session?.spokenNotes else { return false }
        switch transformer.outcome(for: notes) {
        case .needed:
            transformer.start(notes)
            return true
        case .running: return true
        case .untouched, .done, .failed: return false
        }
    }

    func showNotes(in review: ReviewDock) {
        guard let session else { return }
        if voice?.isPending != true { _ = transformNotes() }
        let outcome = notesOutcome
        let failure = voice?.failure ?? transformFailure
        review.setVoice(notes: outcome == .running ? nil : session.shownNotes, transcribing: voice?.isPending == true,
                        transforming: outcome == .running, failure: failure,
                        retry: voice?.canRetry == true || transformFailure != nil)
    }

    func retryNotes() {
        if voice?.canRetry == true {
            voice?.retry()
        } else {
            transformer.retry()
        }
    }
}
