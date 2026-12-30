import AppKit

extension NSMenuItem {

    /// Sets an image that stays visible on macOS 27 and later.
    ///
    /// There, AppKit hides the images of menu items in apps built with the
    /// macOS 26 SDK or later, unless `preferredImageVisibility` is `.visible`.
    /// Klef's images carry meaning (how a keyboard is connected, a warning), so
    /// they ask for it. The property goes through KVC because it only exists in
    /// the macOS 27 SDK, and Klef also builds with an older Xcode.
    func setVisibleImage(_ image: NSImage?) {
        self.image = image

        let visible = 1 // NSMenuItemImageVisibilityVisible
        if responds(to: Selector(("setPreferredImageVisibility:"))) {
            setValue(visible, forKey: "preferredImageVisibility")
        }
    }
}
