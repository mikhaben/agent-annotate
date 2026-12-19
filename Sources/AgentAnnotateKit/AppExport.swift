import AppKit

extension AnnotateApp {
    func whenExportIsReady(_ session: CaptureSession, _ done: @escaping ((any Error)?) async -> Void) -> Task<Void, Never> {
        Task { [weak self, weak session] in
            var failure: (any Error)?
            do { try await session?.prepareExport() } catch { failure = error }
            guard !Task.isCancelled, let self, let session, self.session === session else { return }
            await done(failure)
        }
    }

    func openCaptures(_ session: CaptureSession) {
        guard openingCaptures == nil else { return }
        guard session.exportIsReady else {
            openingCaptures = whenExportIsReady(session) { [weak self, weak session] failure in
                self?.openingCaptures = nil
                if let failure { self?.alert(failure) } else if let session { self?.openCaptures(session) }
            }
            return
        }
        do {
            let images = try session.markedExport().images
            if images.isEmpty { showReview() } else { showViewer(images, images.count - 1) }
        } catch { alert(error) }
    }
}
