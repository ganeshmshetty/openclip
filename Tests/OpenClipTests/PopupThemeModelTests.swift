import XCTest
import Core
@testable import OpenClip

/// The resolution rules the Appearance swatches render through. Pure, so the "what does this
/// choice look like" answer is pinned without a live popup.
final class PopupThemeModelTests: XCTestCase {

    func testDefaultPopupThemeIsFrosted() {
        XCTAssertEqual(SettingKey.popupTheme.defaultValue, "frosted")
    }

    func testCategoryMapsStoredValuesIncludingLegacy() {
        XCTAssertEqual(PopupThemeModel.category(fromStored: "glass"), .glass)
        XCTAssertEqual(PopupThemeModel.category(fromStored: "frosted"), .frosted)
        XCTAssertEqual(PopupThemeModel.category(fromStored: "classic"), .classic)
        // Legacy stored colors meant the solid-color (classic) themes were active.
        XCTAssertEqual(PopupThemeModel.category(fromStored: "system"), .classic)
        XCTAssertEqual(PopupThemeModel.category(fromStored: "light"), .classic)
        XCTAssertEqual(PopupThemeModel.category(fromStored: "dark"), .classic)
        XCTAssertEqual(PopupThemeModel.category(fromStored: "nonsense"), .classic)
    }

    func testClassicTokenResolvesSystemAgainstTheSystemScheme() {
        XCTAssertEqual(PopupThemeModel.classicToken(appearance: "system", systemIsDark: true), "dark")
        XCTAssertEqual(PopupThemeModel.classicToken(appearance: "system", systemIsDark: false), "light")
        XCTAssertEqual(PopupThemeModel.classicToken(appearance: "light", systemIsDark: true), "light")
        XCTAssertEqual(PopupThemeModel.classicToken(appearance: "dark", systemIsDark: false), "dark")
    }

    func testEffectiveSchemePinsLightAndDarkAndFollowsSystem() {
        XCTAssertEqual(PopupThemeModel.effectiveScheme(appearance: "light", systemIsDark: true), .light)
        XCTAssertEqual(PopupThemeModel.effectiveScheme(appearance: "dark", systemIsDark: false), .dark)
        XCTAssertEqual(PopupThemeModel.effectiveScheme(appearance: "system", systemIsDark: true), .dark)
        XCTAssertEqual(PopupThemeModel.effectiveScheme(appearance: "system", systemIsDark: false), .light)
    }

    /// The two axes are independent: a theme swatch is previewed in the current color mode, and a
    /// color-mode swatch in the current theme. Translucent themes always resolve to their token
    /// regardless of the color mode, while Classic folds the mode in. On macOS < 26, "glass"
    /// falls back to "frosted".
    func testTranslucentThemesIgnoreColorModeButClassicHonorsIt() {
        XCTAssertEqual(PopupThemeModel.effectiveTheme(storedTheme: "glass", appearance: "light", systemIsDark: false, supportsLiquidGlass: true), "glass")
        XCTAssertEqual(PopupThemeModel.effectiveTheme(storedTheme: "glass", appearance: "dark", systemIsDark: true, supportsLiquidGlass: true), "glass")
        XCTAssertEqual(PopupThemeModel.effectiveTheme(storedTheme: "glass", appearance: "light", systemIsDark: false, supportsLiquidGlass: false), "frosted")
        XCTAssertEqual(PopupThemeModel.effectiveTheme(storedTheme: "frosted", appearance: "light", systemIsDark: false, supportsLiquidGlass: false), "frosted")
        XCTAssertEqual(PopupThemeModel.effectiveTheme(storedTheme: "frosted", appearance: "dark", systemIsDark: true, supportsLiquidGlass: true), "frosted")
        XCTAssertEqual(PopupThemeModel.effectiveTheme(storedTheme: "classic", appearance: "dark", systemIsDark: false, supportsLiquidGlass: true), "dark")
        XCTAssertEqual(PopupThemeModel.effectiveTheme(storedTheme: "classic", appearance: "light", systemIsDark: true, supportsLiquidGlass: false), "light")
        XCTAssertTrue(PopupThemeModel.isTranslucent("glass"))
        XCTAssertTrue(PopupThemeModel.isTranslucent("frosted"))
        XCTAssertFalse(PopupThemeModel.isTranslucent("light"))
        XCTAssertFalse(PopupThemeModel.isTranslucent("dark"))
    }
}
