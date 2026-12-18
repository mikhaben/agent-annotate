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
        case idle
        case drawing(Gesture)
        case saving(Gesture, task: Task<Void, Never>, shot: Task<CapturedFrame, any Error>)
    }

    private struct Scene {
        let size: CGSize
        let png: Data
        let target: CaptureTarget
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
    var drew: (() -> Void)?
    var shutter: (() -> Void)?

    private var pointer = Pointer.idle
    private var gestureCompletion: ((Bool) -> Void)?
    private var scenes: [UInt64: Scene] = [:]
    private var decoded: [UInt64: CGImage] = [:]
    private var nextScene: UInt64 = 1
    private var displayedScene: UInt64?
    private var endsWhenSaved = false
    private var cleanShot: Task<Void, Never>?
    private var shotTimes: [UInt64: UInt64] = [:]
    private let capture: (CGRect) async throws -> CapturedFrame

    init(target: CaptureTarget, frame: CGRect, startedAt: Date = Date(),
         capture: @escaping (CGRect) async throws -> CapturedFrame) {
        self.target = target
        self.frame = frame
        self.startedAt = startedAt
        self.capture = capture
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
        guard let displayedScene, !endsWhenSaved else { return 0 }
        return marks.active.filter { $0.scene == displayedScene }.count
    }

    var visibleMarks: [InkMark] { settledMarks + [liveMark].compactMap { $0 } }

    var settledMarks: [InkMark] {
        guard let displayedScene, !endsWhenSaved else { return [] }
        return marks.active.enumerated().compactMap { index, mark in
            guard mark.scene == displayedScene else { return nil }
            var shown = mark
            shown.doomed = doomed.contains(index)
            return shown
        }
    }

    var liveMark: InkMark? {
        guard !endsWhenSaved, let gesture = liveGesture, gesture.tool.leavesMark else { return nil }
        let pin = gesture.tool == .pin ? (marks.active.map(\.pin).max() ?? 0) + 1 : 0
        return InkMark(scene: 0, tool: gesture.tool, points: gesture.points, pin: pin)
    }

    private var liveGesture: Gesture? {
        switch pointer {
        case .idle: nil
        case let .drawing(gesture), let .saving(gesture, _, _): gesture
        }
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
        guard phase == .recording else { return }
        if case .drawing = pointer { releasePointer() }
        updateFrame(bounds)
        let returning = tool == nil && next != nil
        tool = next
        if returning { endScreenshot() }
        changed?()
    }

    func borrow(_ on: Bool) {
        guard borrowing != on else { return }
        if on, case .drawing = pointer { releasePointer() }
        borrowing = on
        if !on, tool != nil { endScreenshot() }
        changed?()
    }

    var canEndScreenshot: Bool { phase == .recording && !drawing && (marksOnScreen > 0 || savingMark && !endsWhenSaved) }

    func newScreenshot() {
        guard canEndScreenshot else { return }
        endScreenshot()
        changed?()
    }

    private func endScreenshot() {
        if savingMark { endsWhenSaved = true } else { displayedScene = nil }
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
        var shot: Task<CapturedFrame, any Error>?
        if tool.leavesMark {
            let expected = frame
            shot = Task {
                try Task.checkCancellation()
                return try await capture(expected)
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
        if let drew { drew() } else { changed?() }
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
                        let frame = try await shot.value
                        try Task.checkCancellation()
                        committed = try self?.save(frame, gesture: gesture) == true
                    } catch is CancellationError {
                    } catch {
                        guard !Task.isCancelled else { return }
                        self?.message = error.localizedDescription
                    }
                    guard !Task.isCancelled, let self else { return }
                    self.settlePointer()
                    self.finishGesture(committed: committed)
                }
                pointer = .saving(gesture, task: task, shot: shot)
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
        doomed.formUnion(marks.trailHits(scene: displayedScene, trail: gesture.points.suffix(2)))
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
        if case let .saving(_, task, _) = pointer { task } else { nil }
    }

    private func settlePointer() {
        pointer = .idle
        doomed = []
        if endsWhenSaved { displayedScene = nil }
        endsWhenSaved = false
    }

    func releasePointer() {
        switch pointer {
        case let .drawing(gesture): gesture.shot?.cancel()
        case let .saving(_, task, shot):
            task.cancel()
            shot.cancel()
        case .idle: break
        }
        settlePointer()
        finishGesture(committed: false)
    }

    func undo() {
        let before = marks.active
        marks.undo()
        if let scene = touchedScene(since: before), scene != displayedScene, isRevealable(scene) {
            if before.contains(where: { $0.scene == scene }) { marks.redo() }
            displayedScene = scene
        }
        changed?()
    }

    func redo() {
        let before = marks.active
        marks.redo()
        if let scene = touchedScene(since: before), isRevealable(scene) { displayedScene = scene }
        changed?()
    }

    private func touchedScene(since before: [InkMark]) -> UInt64? {
        func counts(_ marks: [InkMark]) -> [UInt64: Int] { marks.reduce(into: [:]) { $0[$1.scene, default: 0] += 1 } }
        let old = counts(before)
        let new = counts(marks.active)
        return Set(old.keys).union(new.keys).first { old[$0] != new[$0] }
    }

    private func isRevealable(_ scene: UInt64) -> Bool {
        guard let shot = scenes[scene] else { return false }
        return shot.size == frame.size && shot.target == target
    }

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
        let active = marks.active
        return marks.orderedScenes.suffix(count).reversed().compactMap { sceneID in
            guard let scene = scenes[sceneID], scene.size.height > 0 else { return nil }
            if decoded[sceneID] == nil { decoded[sceneID] = try? InkDrawing.image(scene.png) }
            guard let source = decoded[sceneID] else { return nil }
            let size = NSSize(width: (height * scene.size.width / scene.size.height).rounded(), height: height)
            let scale = size.height / scene.size.height
            let sceneMarks = active.filter { $0.scene == sceneID }
            return NSImage(size: size, flipped: false) { rect in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.interpolationQuality = .medium
                context.draw(source, in: rect)
                context.scaleBy(x: scale, y: scale)
                InkDrawing.draw(sceneMarks, in: context, weight: max(0.5, 1 / scale / 4))
                return true
            }
        }
    }

    func togglePause(keepsScreenshot: Bool = false) {
        switch phase {
        case .recording:
            phase = .paused
            borrowing = false
            releasePointer()
        case .paused:
            phase = .recording
            if tool != nil, !keepsScreenshot { endScreenshot() }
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
        scenes.removeAll()
        decoded.removeAll()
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
        let fresh = scenes[scene] == nil
        scenes[scene] = Scene(size: result.frame.size, png: png, target: target)
        decoded[scene] = result.image
        if shotTimes[scene] == nil { shotTimes[scene] = result.captured }
        displayedScene = scene
        message = nil
        pruneScenes()
        if fresh { shutter?() }
        return true
    }

    private func pruneScenes() {
        scenes = scenes.filter { marks.retains($0.key) }
        decoded = decoded.filter { scenes[$0.key] != nil }
    }
}
