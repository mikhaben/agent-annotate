import AppKit
import ScreenCaptureKit
import VikyEngineAppleAudio

enum CaptureIssue: LocalizedError {
    case permission
    case targetLost
    case targetMoved
    case ownWindows
    case marksHidden
    case noImage
    case noVideo

    var errorDescription: String? {
        switch self {
        case .permission:
            "Allow Annotate in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen it."
        case .targetLost:
            "The selected target is unavailable. Reopen it or cancel and select another target."
        case .targetMoved:
            "The window moved or resized during the mark. Select the tool and try again."
        case .ownWindows:
            "Screen capture could not exclude the Annotate controls. Try again."
        case .marksHidden:
            "The video could not include the marks. Pause and resume to try again."
        case .noImage:
            "The selected target did not return an image."
        case .noVideo:
            "There are no recorded video frames to save."
        }
    }
}

enum CaptureTarget: Equatable {
    case display(CGDirectDisplayID, region: CGRect?)
    case window(CGWindowID, owner: pid_t)
}

struct DisplayArea: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect
    var name = "Display"
    var topInset: CGFloat = 0

    @MainActor static var available: [Self] {
        NSScreen.screens.compactMap { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .uint32Value
            else { return nil }
            return Self(id: id, frame: screen.frame, name: screen.localizedName,
                        topInset: max(screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top))
        }
    }

    @MainActor static var fallback: Self? {
        let displays = available
        return displays.first { CGDisplayIsBuiltin($0.id) != 0 } ?? displays.first { $0.id == CGMainDisplayID() }
            ?? displays.first
    }
}

struct CaptureGeometry: Equatable {
    let frame: CGRect
    let sourceRect: CGRect?
    let width: Int
    let height: Int

    static func display(frame: CGRect, region: CGRect?, scale: CGFloat) throws -> Self {
        guard scale.isFinite, scale >= 1, frame.width > 0, frame.height > 0 else {
            throw CaptureIssue.targetLost
        }
        guard let region else {
            return Self(frame: frame, sourceRect: nil, width: Int((frame.width * scale).rounded()),
                        height: Int((frame.height * scale).rounded()))
        }
        guard frame.contains(region), !region.isEmpty else { throw CaptureIssue.targetLost }
        let left = ceil((region.minX - frame.minX) * scale)
        let right = floor((region.maxX - frame.minX) * scale)
        let top = ceil((frame.maxY - region.maxY) * scale)
        let bottom = floor((frame.maxY - region.minY) * scale)
        guard right > left, bottom > top else { throw CaptureIssue.targetLost }
        let source = CGRect(x: left / scale, y: top / scale, width: (right - left) / scale,
                            height: (bottom - top) / scale)
        let aligned = CGRect(x: frame.minX + source.minX, y: frame.maxY - source.maxY,
                             width: source.width, height: source.height)
        return Self(frame: aligned, sourceRect: source, width: Int(right - left),
                    height: Int(bottom - top))
    }

    static func part(of window: CGRect, on displays: [DisplayArea]) -> (display: DisplayArea, region: CGRect)? {
        displays.map { (display: $0, region: $0.frame.intersection(window)) }
            .filter { !$0.region.isEmpty }
            .max { $0.region.width * $0.region.height < $1.region.width * $1.region.height }
    }

    static func window(frame: CGRect, scale: CGFloat) throws -> Self {
        try display(frame: frame, region: nil, scale: scale)
    }
}

struct CapturedFrame {
    let image: CGImage
    let frame: CGRect
    let captured: UInt64
}

struct WindowChoice: Equatable {
    let id: CGWindowID
    let owner: pid_t
    let frame: CGRect
    var app = ""
    var bundle: String?
}

extension WindowChoice {
    @MainActor
    init?(_ entry: [String: Any]) {
        func number(_ key: CFString) -> NSNumber? { entry[key as String] as? NSNumber }
        guard let id = number(kCGWindowNumber)?.uint32Value, let owner = number(kCGWindowOwnerPID)?.int32Value,
              number(kCGWindowLayer)?.intValue == 0, (number(kCGWindowAlpha)?.doubleValue ?? 1) > 0,
              (number(kCGWindowSharingState)?.uint32Value ?? 1) != CGWindowSharingType.none.rawValue,
              let bounds = entry[kCGWindowBounds as String] as? [String: Any],
              let quartz = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              quartz.width > 0, quartz.height > 0 else { return nil }
        self.init(id: id, owner: owner, frame: NativeCapture.appKitFrame(quartz),
                  app: entry[kCGWindowOwnerName as String] as? String ?? "Window",
                  bundle: NSRunningApplication(processIdentifier: owner)?.bundleIdentifier)
    }
}

@MainActor
struct NativeCapture {
    func windowChoices() -> [WindowChoice] {
        let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                  kCGNullWindowID) as? [[String: Any]] ?? []
        return onScreen.compactMap { entry in
            guard let choice = WindowChoice(entry), !isAnnotate(choice) else { return nil }
            return choice
        }
    }

    private func isAnnotate(_ window: WindowChoice) -> Bool {
        window.owner == getpid() || (window.bundle != nil && window.bundle == Bundle.main.bundleIdentifier)
    }

    func bounds(_ target: CaptureTarget) async throws -> CGRect {
        try await resolve(target).geometry.frame
    }

    func capture(_ target: CaptureTarget, expected: CGRect) async throws -> CapturedFrame {
        let resolved = try await resolve(target)
        guard resolved.geometry.frame == expected else { throw CaptureIssue.targetMoved }
        let captured = AppleAudioInput.captureClockNanoseconds
        let image = try await SCScreenshotManager.captureImage(contentFilter: resolved.filter,
                                                                configuration: resolved.configuration)
        try Task.checkCancellation()
        guard try currentFrame(target, resolved: resolved.geometry) == expected else {
            throw CaptureIssue.targetMoved
        }
        guard image.width == resolved.geometry.width, image.height == resolved.geometry.height else {
            throw CaptureIssue.noImage
        }
        return CapturedFrame(image: image, frame: expected, captured: captured)
    }

    func currentFrame(_ target: CaptureTarget, resolved: CaptureGeometry? = nil) throws -> CGRect {
        switch target {
        case let .display(id, region):
            guard let display = DisplayArea.available.first(where: { $0.id == id }),
                  display.frame.contains(region ?? display.frame)
            else { throw CaptureIssue.targetLost }
            if let source = resolved?.sourceRect {
                return CGRect(x: display.frame.minX + source.minX, y: display.frame.maxY - source.maxY,
                              width: source.width, height: source.height)
            }
            return region ?? display.frame
        case let .window(id, owner):
            let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                      kCGNullWindowID) as? [[String: Any]] ?? []
            guard let entry = onScreen.first(where: {
                ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id
                    && ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == owner
            }), let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { throw CaptureIssue.targetLost }
            return Self.appKitFrame(rect)
        }
    }

    func resolve(_ target: CaptureTarget, including overlay: CGWindowID? = nil) async throws -> CaptureRequest {
        let catalog = try await shareableContent(showing: overlay)
        let filter: SCContentFilter
        let geometry: CaptureGeometry
        switch target {
        case let .display(id, region):
            guard let display = catalog.displays.first(where: { $0.displayID == id }),
                  let screen = DisplayArea.available.first(where: { $0.id == id })
            else { throw CaptureIssue.targetLost }
            let ownApps = catalog.applications.filter(isAnnotate)
            let shown = catalog.windows.filter { $0.windowID == overlay }
            let ownWindows = catalog.windows.filter { ($0.owningApplication.map(isAnnotate) ?? false) && $0.windowID != overlay }
            if ownApps.contains(where: { $0.processID == getpid() }) {
                filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: shown)
            } else {
                let visibleIds = Set(NSApp.windows.filter(\.isVisible).compactMap {
                    CGWindowID(exactly: $0.windowNumber)
                })
                guard visibleIds.isSubset(of: Set(ownWindows.map(\.windowID))) else {
                    throw CaptureIssue.ownWindows
                }
                filter = SCContentFilter(display: display, excludingWindows: ownWindows)
            }
            geometry = try .display(frame: screen.frame, region: region, scale: CGFloat(filter.pointPixelScale))
        case let .window(id, owner):
            guard let window = catalog.windows.first(where: {
                $0.windowID == id && $0.isOnScreen && $0.owningApplication?.processID == owner
            }), let app = window.owningApplication, !isAnnotate(app) else { throw CaptureIssue.targetLost }
            let frame = Self.appKitFrame(window.frame)
            if overlay != nil {
                guard let part = CaptureGeometry.part(of: frame, on: DisplayArea.available),
                      let display = catalog.displays.first(where: { $0.displayID == part.display.id })
                else { throw CaptureIssue.targetLost }
                let overlayWindows = catalog.windows.filter { $0.windowID == overlay }
                filter = SCContentFilter(display: display, including: [window] + overlayWindows)
                geometry = try .display(frame: part.display.frame, region: part.region,
                                        scale: CGFloat(filter.pointPixelScale))
            } else {
                filter = SCContentFilter(desktopIndependentWindow: window)
                geometry = try .window(frame: frame, scale: CGFloat(filter.pointPixelScale))
            }
        }

        let config = SCStreamConfiguration()
        config.width = geometry.width
        config.height = geometry.height
        if let sourceRect = geometry.sourceRect { config.sourceRect = sourceRect }
        config.showsCursor = false
        config.capturesAudio = false
        if case .window = target { config.includeChildWindows = false }
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        config.captureResolution = .best
        return CaptureRequest(filter: filter, configuration: config, geometry: geometry)
    }

    private func shareableContent(showing overlay: CGWindowID? = nil) async throws -> SCShareableContent {
        guard CGPreflightScreenCaptureAccess() else { throw CaptureIssue.permission }
        for _ in 0..<5 {
            let catalog = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            if overlay == nil || catalog.windows.contains(where: { $0.windowID == overlay }) { return catalog }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CaptureIssue.marksHidden
    }

    private func isAnnotate(_ app: SCRunningApplication) -> Bool {
        app.processID == getpid() || app.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    static func appKitFrame(_ quartz: CGRect) -> CGRect {
        let primaryHeight = DisplayArea.available.first(where: { $0.id == CGMainDisplayID() })?
            .frame.maxY ?? 0
        return CGRect(x: quartz.minX, y: primaryHeight - quartz.maxY, width: quartz.width, height: quartz.height)
    }
}

struct CaptureRequest {
    let filter: SCContentFilter
    let configuration: SCStreamConfiguration
    let geometry: CaptureGeometry
}
