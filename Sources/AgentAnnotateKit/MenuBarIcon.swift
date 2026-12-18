import AppKit

enum MenuBarIcon {
    static let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 18 18" width="18" height="18">"#
        + ##"<g transform="translate(-1.21 -0.47) scale(0.82)" fill="none" stroke="#000" stroke-width="2.05" "##
        + #"stroke-linecap="round" stroke-linejoin="round"><path d="M12 14.34V12l8.71-5"/>"#
        + #"<path d="M16.511 21.141a2 2 0 0 0 .854-.506l4.013-4.009a1 1 0 1 0-3.004-3.004l-4.01 4.012a2 2 0 0 0-.506.854l-.837 2.87a.5.5 0 0 0 .599.626z"/>"#
        + #"<path d="M21 9.114V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l5.087 2.907"/>"#
        + #"<path d="M3.29 7 12 12"/><path d="m7.5 4.27 9 5.15"/></g></svg>"#

    @MainActor
    static func image() -> NSImage {
        guard let image = NSImage(data: Data(svg.utf8)) else {
            preconditionFailure("AppKit reads the built-in menu bar SVG")
        }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        image.accessibilityDescription = "Annotate"
        return image
    }
}
