@testable import AgentAnnotateKit
import AppKit
import ObjectiveC
import QuartzCore

enum Meter {
    static var wall: Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000 }
    static var cpu: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000 }

    static var footprint: Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : .nan
    }

    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, Int((Double(sorted.count) * fraction).rounded(.up)) - 1)]
    }

    static func triple(_ values: [Double]) -> String {
        let shown = [0.5, 0.95, 1].map { String(format: "%.2f", percentile(values, $0)) }
        return shown.joined(separator: " / ")
    }
}

@MainActor
enum DrawCount {
    private(set) static var views = 0
    private(set) static var overlayArea: CGFloat = 0
    static weak var overlay: NSWindow?
    private static var installed = false

    static func reset() {
        views = 0
        overlayArea = 0
    }

    static func install() {
        guard !installed else { return }
        installed = true
        guard let image = class_getImageName(AnnotateApp.self) else { return }
        var count: UInt32 = 0
        guard let names = objc_copyClassNamesForImage(image, &count) else { return }
        defer { free(UnsafeMutableRawPointer(mutating: names)) }
        for index in 0..<Int(count) {
            guard let type = objc_lookUpClass(names[index]), isView(type), overridesDraw(type) else { continue }
            wrap(type)
        }
    }

    private static func isView(_ type: AnyClass) -> Bool {
        var next: AnyClass? = type
        while let current = next {
            if current == NSView.self { return true }
            next = class_getSuperclass(current)
        }
        return false
    }

    private static func overridesDraw(_ type: AnyClass) -> Bool {
        let selector = #selector(NSView.draw(_:))
        guard let method = class_getInstanceMethod(type, selector), let parent = class_getSuperclass(type) else { return false }
        return class_getInstanceMethod(parent, selector) != method
    }

    private static func wrap(_ type: AnyClass) {
        let selector = #selector(NSView.draw(_:))
        guard let method = class_getInstanceMethod(type, selector) else { return }
        typealias Draw = @convention(c) (NSView, Selector, NSRect) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Draw.self)
        let counted: @convention(block) @MainActor (NSView, NSRect) -> Void = { view, rect in
            if view.isMember(of: type) { record(view, rect) }
            original(view, selector, rect)
        }
        method_setImplementation(method, imp_implementationWithBlock(counted))
    }

    private static func record(_ view: NSView, _ rect: NSRect) {
        views += 1
        guard let overlay, view.window === overlay else { return }
        overlayArea += rect.width * rect.height
    }
}

@MainActor
final class FrameMeter {
    struct Tick {
        let handler: Double
        let total: Double
        let cpu: Double
        let views: Int
        let overlayArea: CGFloat
    }

    let windows: [NSWindow]
    private(set) var ticks: [Tick] = []
    private(set) var between: [Double] = []

    init(_ windows: [NSWindow]) { self.windows = windows }

    var totals: [Double] { ticks.map(\.total) }
    var longestBetween: Double { between.max() ?? 0 }
    var longestWork: Double { max(ticks.map(\.cpu).max() ?? 0, longestBetween) }

    func settle() {
        for window in windows { window.displayIfNeeded() }
        CATransaction.flush()
    }

    func measure(_ act: () -> Void) {
        DrawCount.reset()
        let began = Meter.wall
        let spent = Meter.cpu
        act()
        let handled = Meter.wall
        settle()
        ticks.append(Tick(handler: handled - began, total: Meter.wall - began, cpu: Meter.cpu - spent,
                          views: DrawCount.views, overlayArea: DrawCount.overlayArea))
    }

    func idle(until deadline: Double) async throws {
        repeat {
            let spent = Meter.cpu
            try await Task.sleep(for: .microseconds(500))
            between.append(Meter.cpu - spent)
        } while Meter.wall < deadline
    }

    func pace(_ count: Int, every interval: Double = 1_000 / 120, _ act: (Int) -> Void) async throws {
        let began = Meter.wall
        for index in 0..<count {
            try await idle(until: began + Double(index) * interval)
            measure { act(index) }
        }
    }
}
