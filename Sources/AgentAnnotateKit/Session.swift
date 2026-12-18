import AppKit

@MainActor
final class CaptureSession {
    enum Phase { case recording, paused, review, closed }

    private struct Gesture {
        let tool: InkTool
        var points: [CGPoint]
        let shot: Task<LandedShot, any Error>?
    }

    private enum Pointer {
        case idle
        case drawing(Gesture)
        case saving(task: Task<Void, Never>, shot: Task<LandedShot, any Error>)
    }

    struct RemovedCapture {
        let image: Data
        let index: Int
        let scene: Bool
    }

    let marks = Marks()
    let startedAt: Date
    private(set) var target: CaptureTarget
    private(set) var phase: Phase = .recording
    private(set) var frame: CGRect
    private(set) var reviewImages: [Data] = []
    private(set) var takingCleanShot = false
    private(set) var message: String?
    private(set) var tool: InkTool? = .pen
    private(set) var borrowing = false
    private(set) var doomed: Set<Int> = []
    var text = ""
    var spoken: [SpokenTake] = []
    var changed: (() -> Void)?
    var shutter: (() -> Void)?

    private var pointer = Pointer.idle
    private var gestureCompletion: ((Bool) -> Void)?
    let shots = SceneShots()
    private var nextScene: UInt64 = 1
    private var displayedScene: UInt64?
    private var cleanShot: Task<Void, Never>?
    private var shotTimes: [UInt64: UInt64] = [:]
    private let capture: (CGRect) async throws -> CapturedFrame

    init(target: CaptureTarget, frame: CGRect, startedAt: Date = Date(),
         capture: @escaping (CGRect) async throws -> CapturedFrame) {
        self.target = target
        self.frame = frame
        self.startedAt = startedAt
        self.capture = capture
        shots.thumbnailDrawn = { [weak self] in self?.changed?() }
    }

    var capturesPointer: Bool { phase == .recording && tool != nil && !borrowing }

    var drawing: Bool {
        if case .drawing = pointer { true } else { false }
    }

    var savingMark: Bool {
        if case .saving = pointer { true } else { false }
    }

    var screenshotCount: Int { marks.orderedScenes.count }

    var marksOnScreen: Int {
        guard let displayedScene else { return 0 }
        return marks.active.filter { $0.scene == displayedScene }.count
    }

    var visibleMarks: [InkMark] {
        var visible: [InkMark] = []
        for (index, mark) in marks.active.enumerated() where mark.scene == displayedScene {
            var shown = mark
            shown.doomed = doomed.contains(index)
            visible.append(shown)
        }
        if case let .drawing(gesture) = pointer, gesture.tool.leavesMark {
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

    var notesShots: [NotesShot] {
        let kept = Set(marks.orderedScenes)
        return shotTimes.sorted { $0.key < $1.key }.map { NotesShot(captured: $0.value, kept: kept.contains($0.key)) }
    }

    func screenshot(shownAt clock: UInt64) -> Int? {
        let kept = Array(marks.orderedScenes)
        return kept.indices.filter { shotTimes[kept[$0]].map { $0 <= clock } ?? false }
            .max { (shotTimes[kept[$0]] ?? 0, $0) < (shotTimes[kept[$1]] ?? 0, $1) }
    }

    func select(_ next: InkTool?, at bounds: CGRect) {
        guard phase == .recording, !savingMark else { return }
        if case .drawing = pointer { releasePointer() }
        updateFrame(bounds)
        tool = next
        changed?()
    }

    func borrow(_ on: Bool) {
        guard borrowing != on else { return }
        if on, case .drawing = pointer { releasePointer() }
        borrowing = on
        changed?()
    }

    func updateFrame(_ bounds: CGRect) {
        if bounds.size != frame.size { displayedScene = nil }
        frame = bounds
    }

    func retarget(_ next: CaptureTarget, frame bounds: CGRect) {
        releasePointer()
        target = next
        displayedScene = nil
        frame = bounds
        changed?()
    }

    func begin(at point: CGPoint) {
        guard capturesPointer, case .idle = pointer, let tool,
              CGRect(origin: .zero, size: frame.size).contains(point)
        else { return }
        var shot: Task<LandedShot, any Error>?
        if tool.leavesMark {
            let expected = frame
            shot = Task {
                try Task.checkCancellation()
                return try await LandedShot.prepare(capture(expected), budget: shots.budget)
            }
        }
        pointer = .drawing(Gesture(tool: tool, points: [point], shot: shot))
        updateDoomed()
        changed?()
    }

    func drag(to point: CGPoint) {
        guard case var .drawing(gesture) = pointer, gesture.tool != .pin else { return }
        let clamped = CGPoint(x: min(max(0, point.x), frame.width),
                              y: min(max(0, point.y), frame.height))
        switch gesture.tool {
        case .pen, .eraser, .laser:
            if gesture.points.last != clamped { gesture.points.append(clamped) }
        case .arrow, .rectangle, .pin:
            gesture.points = Array(gesture.points.prefix(1)) + [clamped]
        }
        pointer = .drawing(gesture)
        if gesture.tool == .eraser { updateDoomed() }
        changed?()
    }

    func end(at point: CGPoint) {
        drag(to: point)
        guard case let .drawing(gesture) = pointer else { return }
        pointer = .idle
        doomed = []
        if let shot = gesture.shot {
            if (gesture.tool == .arrow || gesture.tool == .rectangle), gesture.points.first == gesture.points.last {
                shot.cancel()
                finishGesture(committed: false)
            } else {
                let task = Task { [weak self] in
                    var committed = false
                    do {
                        let landed = try await shot.value
                        try Task.checkCancellation()
                        committed = try self?.save(landed, gesture: gesture) == true
                    } catch is CancellationError {
                    } catch {
                        guard !Task.isCancelled else { return }
                        self?.message = error.localizedDescription
                    }
                    guard !Task.isCancelled, let self else { return }
                    self.pointer = .idle
                    self.finishGesture(committed: committed)
                }
                pointer = .saving(task: task, shot: shot)
                changed?()
            }
        } else if gesture.tool == .eraser, let displayedScene {
            let committed = marks.erase(scene: displayedScene, trail: gesture.points)
            pruneScenes()
            finishGesture(committed: committed)
        } else {
            finishGesture(committed: false)
        }
    }

    private func updateDoomed() {
        guard case let .drawing(gesture) = pointer, gesture.tool == .eraser, let displayedScene else {
            doomed = []
            return
        }
        doomed = marks.trailHits(scene: displayedScene, trail: gesture.points)
    }

    func afterCurrentGesture(_ completion: @escaping (Bool) -> Void) -> Bool {
        switch pointer {
        case .drawing, .saving:
            gestureCompletion = completion
            return true
        case .idle:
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
        case .idle: break
        }
        pointer = .idle
        doomed = []
        finishGesture(committed: false)
    }

    func undo() { marks.undo(); changed?() }
    func redo() { marks.redo(); changed?() }

    func clearScreen() -> Int {
        guard phase == .recording, !savingMark, let displayedScene else { return 0 }
        let cleared = marksOnScreen
        guard cleared > 0 else { return 0 }
        releasePointer()
        marks.removeScene(displayedScene)
        pruneScenes()
        changed?()
        return cleared
    }

    func recentThumbnails(_ count: Int, height: CGFloat) -> [NSImage] {
        sceneMarks.suffix(count).reversed().compactMap { shots.thumbnail($0.scene, $0.marks, height: height) }
    }

    private var sceneMarks: [(scene: UInt64, marks: [InkMark])] {
        let marked = Dictionary(grouping: marks.active, by: \.scene)
        return marks.orderedScenes.map { ($0, marked[$0] ?? []) }
    }

    func togglePause() {
        switch phase {
        case .recording:
            phase = .paused
            borrowing = false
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

    var exportIsReady: Bool { sceneMarks.allSatisfy { shots.ready($0.scene, $0.marks) } }

    func prepareExport() async throws {
        while !exportIsReady {
            for job in sceneMarks.map({ shots.compose($0.scene, $0.marks) }) { _ = try await job.value }
            try Task.checkCancellation()
        }
    }

    func markedExport() throws -> CaptureExport {
        CaptureExport(text: copiedText, images: try sceneMarks.map { try shots.composeNow($0.scene, $0.marks) })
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
                let png = try await SceneShots.compose(result.image, size: result.frame.size)
                try Task.checkCancellation()
                self.reviewImages = [png]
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

    func removeReviewCapture(at index: Int) -> RemovedCapture? {
        guard phase == .review, reviewImages.indices.contains(index) else { return nil }
        let scenes = marks.orderedScenes
        let scene = scenes.indices.contains(index) && marks.removeScene(scenes[index])
        let removed = RemovedCapture(image: reviewImages.remove(at: index), index: index, scene: scene)
        changed?()
        return removed
    }

    func restore(_ removed: RemovedCapture) {
        guard phase == .review, removed.index <= reviewImages.count else { return }
        if removed.scene { marks.undo() }
        reviewImages.insert(removed.image, at: removed.index)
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
        shots.removeAll()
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

    private func save(_ landed: LandedShot, gesture: Gesture) throws -> Bool {
        guard phase == .recording, frame == landed.frame.frame else { throw CaptureIssue.targetMoved }
        let scene: UInt64
        if let displayedScene, shots.matches(displayedScene, landed) {
            scene = displayedScene
        } else {
            scene = nextScene
            nextScene += 1
        }
        guard marks.add(scene: scene, tool: gesture.tool, points: gesture.points) else { return false }
        let fresh = !shots.holds(scene)
        if fresh {
            if let left = sceneMarks.dropLast().last { _ = shots.compose(left.scene, left.marks) }
            shots.land(landed, as: scene)
        }
        if shotTimes[scene] == nil { shotTimes[scene] = landed.frame.captured }
        displayedScene = scene
        message = nil
        pruneScenes()
        if fresh { shutter?() }
        return true
    }

    private func pruneScenes() { shots.keep(marks.retains) }
}
