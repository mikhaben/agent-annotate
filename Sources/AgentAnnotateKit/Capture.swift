import AppKit
import ScreenCaptureKit
import VikyEngineAppleAudio

enum CaptureIssue: LocalizedError {
    case permission
    case targetLost
    case targetMoved
    case ownWindows
    case noImage
    case noVideo

    var errorDescription: String? {
        switch self {
        case .permission:
            "Allow Agent Annotate in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen it."
        case .targetLost:
            "The selected target is unavailable. Reopen it or cancel and select another target."
        case .targetMoved:
            "The window moved or resized during the mark. Select the tool and try again."
        case .ownWindows:
            "Screen capture could not exclude the Agent Annotate controls. Try again."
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

struct DisplayArea {
    let id: CGDirectDisplayID
    let frame: CGRect

    @MainActor static var available: [Self] {
        NSScreen.screens.compactMap { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .uint32Value
            else { return nil }
            return Self(id: id, frame: screen.frame)
        }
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

    static func window(frame: CGRect, scale: CGFloat) throws -> Self {
        try display(frame: frame, region: nil, scale: scale)
    }
}

struct CapturedFrame {
    let image: CGImage
    let frame: CGRect
    let captured: UInt64
}

struct WindowChoice {
    let id: CGWindowID
    let owner: pid_t
    let frame: CGRect
}

@MainActor
struct NativeCapture {
    func windowChoices() async throws -> [WindowChoice] {
        let catalog = try await shareableContent()
        let windows = Dictionary(uniqueKeysWithValues: catalog.windows.map { ($0.windowID, $0) })
        let ordered = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]] ?? []
        return ordered.compactMap { entry in
            guard let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let window = windows[id], window.windowLayer == 0,
                  let app = window.owningApplication, !isAnnotate(app),
                  window.frame.width > 0, window.frame.height > 0
            else { return nil }
            return WindowChoice(id: id, owner: app.processID, frame: appKitFrame(window.frame))
        }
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
            return appKitFrame(rect)
        }
    }

    func resolve(_ target: CaptureTarget) async throws -> CaptureRequest {
        let catalog = try await shareableContent()
        let filter: SCContentFilter
        let geometry: CaptureGeometry
        switch target {
        case let .display(id, region):
            guard let display = catalog.displays.first(where: { $0.displayID == id }),
                  let screen = DisplayArea.available.first(where: { $0.id == id })
            else { throw CaptureIssue.targetLost }
            let ownApps = catalog.applications.filter(isAnnotate)
            let ownWindows = catalog.windows.filter { $0.owningApplication.map(isAnnotate) ?? false }
            if ownApps.contains(where: { $0.processID == getpid() }) {
                filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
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
            filter = SCContentFilter(desktopIndependentWindow: window)
            geometry = try .window(frame: appKitFrame(window.frame), scale: CGFloat(filter.pointPixelScale))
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

    private func shareableContent() async throws -> SCShareableContent {
        guard CGPreflightScreenCaptureAccess() else { throw CaptureIssue.permission }
        return try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    }

    private func isAnnotate(_ app: SCRunningApplication) -> Bool {
        app.processID == getpid() || app.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    private func appKitFrame(_ quartz: CGRect) -> CGRect {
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
