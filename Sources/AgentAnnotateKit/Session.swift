import AppKit

@MainActor
final class CaptureSession {
    enum Phase { case recording, paused, review, closed }

    private struct Gesture {
        let tool: InkTool
        var points: [CGPoint]
        let shot: Task<CapturedFrame, any Error>?
    }

    private enum Pointer {
        case through
        case armed(InkTool)
        case drawing(Gesture)
        case saving(task: Task<Void, Never>, shot: Task<CapturedFrame, any Error>)
    }

    private struct Scene {
        let size: CGSize
        let png: Data
    }

    let marks = Marks()
    let target: CaptureTarget
    private(set) var phase: Phase = .recording
    private(set) var frame: CGRect
    private(set) var reviewImages: [Data] = []
    private(set) var takingCleanShot = false
    private(set) var message: String?
    var text = ""
    var spoken: [SpokenTake] = []
    var changed: (() -> Void)?

    private var pointer = Pointer.through
    private var gestureCompletion: ((Bool) -> Void)?
    private var scenes: [UInt64: Scene] = [:]
    private var nextScene: UInt64 = 1
    private var displayedScene: UInt64?
    private var cleanShot: Task<Void, Never>?
    private var shotTimes: [UInt64: UInt64] = [:]
    private let capture: (CGRect) async throws -> CapturedFrame

    init(target: CaptureTarget, frame: CGRect, capture: @escaping (CGRect) async throws -> CapturedFrame) {
        self.target = target
        self.frame = frame
        self.capture = capture
    }

    var tool: InkTool? {
        switch pointer {
        case let .armed(tool): tool
        case let .drawing(gesture): gesture.tool
        case .through, .saving: nil
        }
    }

    var capturesPointer: Bool { tool != nil }

    var savingMark: Bool {
        if case .saving = pointer { true } else { false }
    }

    var visibleMarks: [InkMark] {
        var visible = marks.active.filter { $0.scene == displayedScene }
        if case let .drawing(gesture) = pointer, gesture.tool != .eraser {
            let pin = (marks.active.map(\.pin).max() ?? 0) + 1
            visible.append(InkMark(scene: 0, tool: gesture.tool, points: gesture.points, pin: pin))
        }
        return visible
    }

    var export: CaptureExport { CaptureExport(text: copiedText, images: reviewImages) }

    var copiedText: String { SpokenNotes.join(instructions: text, notes: shownNotes) }

    var spokenNotes: String? { SpokenNotes.block(takes: spoken, shots: notesShots) }

    var shownNotes: String? { spokenNotes.map { transformed?($0) ?? $0 } }

    var transformed: ((String) -> String?)?

    private var notesShots: [NotesShot] {
        let kept = Set(marks.orderedScenes)
        return shotTimes.sorted { $0.key < $1.key }.map { NotesShot(captured: $0.value, kept: kept.contains($0.key)) }
    }

    func arm(_ tool: InkTool, at bounds: CGRect) {
        guard phase == .recording, !savingMark else { return }
        let wasSelected = self.tool == tool
        releasePointer()
        updateFrame(bounds)
        if !wasSelected { pointer = .armed(tool) }
        changed?()
    }

    func updateFrame(_ bounds: CGRect) {
        if bounds.size != frame.size { displayedScene = nil }
        frame = bounds
    }

    func begin(at point: CGPoint) {
        guard phase == .recording, case let .armed(tool) = pointer,
              CGRect(origin: .zero, size: frame.size).contains(point)
        else { return }
        var shot: Task<CapturedFrame, any Error>?
        if tool != .eraser {
            let expected = frame
            shot = Task {
                try Task.checkCancellation()
                return try await capture(expected)
            }
        }
        pointer = .drawing(Gesture(tool: tool, points: [point], shot: shot))
        changed?()
    }

    func drag(to point: CGPoint) {
        guard case var .drawing(gesture) = pointer, gesture.tool != .pin, gesture.tool != .eraser else {
            return
        }
        let clamped = CGPoint(x: min(max(0, point.x), frame.width),
                              y: min(max(0, point.y), frame.height))
        if gesture.tool == .pen {
            if gesture.points.last != clamped { gesture.points.append(clamped) }
        } else {
            gesture.points = Array(gesture.points.prefix(1)) + [clamped]
        }
        pointer = .drawing(gesture)
        changed?()
    }

    func end(at point: CGPoint) {
        drag(to: point)
        guard case let .drawing(gesture) = pointer else { return }
        pointer = .through
        if let shot = gesture.shot {
            if (gesture.tool == .arrow || gesture.tool == .rectangle), gesture.points.first == gesture.points.last {
                shot.cancel()
                finishGesture(committed: false)
            } else {
                let task = Task { [weak self] in
                    var committed = false
                    do {
                        let frame = try await shot.value
                        try Task.checkCancellation()
                        committed = try self?.save(frame, gesture: gesture) == true
                    } catch is CancellationError {
                    } catch {
                        guard !Task.isCancelled else { return }
                        self?.message = error.localizedDescription
                    }
                    guard !Task.isCancelled, let self else { return }
                    self.pointer = .through
                    self.finishGesture(committed: committed)
                }
                pointer = .saving(task: task, shot: shot)
                changed?()
            }
        } else if let displayedScene, let position = gesture.points.first {
            let committed = marks.erase(scene: displayedScene, at: position)
            pruneScenes()
            finishGesture(committed: committed)
        } else {
            finishGesture(committed: false)
        }
    }

    func afterCurrentGesture(_ completion: @escaping (Bool) -> Void) -> Bool {
        switch pointer {
        case .drawing, .saving:
            gestureCompletion = completion
            return true
        case .through, .armed:
            return false
        }
    }

    private func finishGesture(committed: Bool) {
        let completion = gestureCompletion
        gestureCompletion = nil
        changed?()
        completion?(committed)
    }

    var pendingMark: Task<Void, Never>? {
        if case let .saving(task, _) = pointer { task } else { nil }
    }

    func releasePointer() {
        switch pointer {
        case let .drawing(gesture): gesture.shot?.cancel()
        case let .saving(task, shot):
            task.cancel()
            shot.cancel()
        case .through, .armed: break
        }
        pointer = .through
        finishGesture(committed: false)
    }

    func undo() { marks.undo(); changed?() }
    func redo() { marks.redo(); changed?() }

    func clear() {
        marks.clear()
        releasePointer()
    }

    func togglePause() {
        switch phase {
        case .recording:
            phase = .paused
            releasePointer()
        case .paused:
            phase = .recording
            changed?()
        case .review, .closed:
            break
        }
    }

    func review(images: [Data]? = nil) throws {
        guard phase == .recording || phase == .paused, !savingMark else { return }
        reviewImages = try images ?? markedExport().images
        phase = .review
        message = nil
        releasePointer()
    }

    func markedExport() throws -> CaptureExport {
        let active = marks.active
        let images = try marks.orderedScenes.map { sceneID in
            guard let scene = scenes[sceneID] else { throw CaptureIssue.noImage }
            let image = try InkDrawing.composite(InkDrawing.image(scene.png), size: scene.size,
                                                 marks: active.filter { $0.scene == sceneID })
            return try InkDrawing.png(image)
        }
        return CaptureExport(text: copiedText, images: images)
    }

    func captureClean(at bounds: CGRect) {
        guard phase == .review, marks.count == 0, !takingCleanShot else { return }
        takingCleanShot = true
        message = nil
        cleanShot = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                let result = try await self.capture(bounds)
                try Task.checkCancellation()
                let image = try InkDrawing.composite(result.image, size: result.frame.size, marks: [])
                self.reviewImages = [try InkDrawing.png(image)]
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self.message = error.localizedDescription
            }
            guard !Task.isCancelled else { return }
            self.cleanShot = nil
            self.takingCleanShot = false
            self.changed?()
        }
        changed?()
    }

    func waitForCleanShot() async { await cleanShot?.value }

    func removeReviewCapture(at index: Int) {
        guard phase == .review, reviewImages.indices.contains(index) else { return }
        let scenes = marks.orderedScenes
        if scenes.indices.contains(index) { marks.removeScene(scenes[index]) }
        reviewImages.remove(at: index)
        changed?()
    }

    func resume() {
        guard phase == .review else { return }
        abandonReview()
        phase = .recording
        changed?()
    }

    func discard() {
        phase = .closed
        abandonReview()
        scenes.removeAll()
        displayedScene = nil
        shotTimes.removeAll()
        text = ""
        spoken.removeAll()
        message = nil
        releasePointer()
    }

    private func abandonReview() {
        reviewImages.removeAll()
        cleanShot?.cancel()
        cleanShot = nil
        takingCleanShot = false
    }

    private func save(_ result: CapturedFrame, gesture: Gesture) throws -> Bool {
        guard phase == .recording, frame == result.frame else { throw CaptureIssue.targetMoved }
        let png = try InkDrawing.png(result.image)
        let scene: UInt64
        if let displayedScene, let last = scenes[displayedScene], last.size == result.frame.size,
           last.png == png {
            scene = displayedScene
        } else {
            scene = nextScene
            nextScene += 1
        }
        guard marks.add(scene: scene, tool: gesture.tool, points: gesture.points) else { return false }
        scenes[scene] = Scene(size: result.frame.size, png: png)
        if shotTimes[scene] == nil { shotTimes[scene] = result.captured }
        displayedScene = scene
        message = nil
        pruneScenes()
        return true
    }

    private func pruneScenes() {
        scenes = scenes.filter { marks.retains($0.key) }
    }
}
