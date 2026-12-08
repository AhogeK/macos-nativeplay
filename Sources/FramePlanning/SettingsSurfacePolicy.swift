import Foundation

/// Geometry for settings popups.
///
/// AppKit normally aligns the selected menu item with the button. A lower item such as `Medium`
/// then opens upward and covers the row above. Settings popups place the menu's top edge just
/// below the button instead, keeping all labels visible while the menu tracks.
public enum SettingsSurfacePolicy {
    public static let popupMenuGap: Double = 4

    public static func popupMenuOriginY(forButtonMaxY y: Double) -> Double {
        y + popupMenuGap
    }
}
