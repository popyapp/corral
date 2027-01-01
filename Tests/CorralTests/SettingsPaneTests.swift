import AppKit
import XCTest
@testable import Corral

final class SettingsPaneTests: XCTestCase {

    /// The raw values are what the window remembers its tab by; renaming one
    /// would quietly send everyone back to General.
    func testTheTabsKeepTheirOrderAndNames() {
        XCTAssertEqual(SettingsPane.allCases.map(\.rawValue), ["general", "usage", "alerts", "history", "updates"])
        XCTAssertEqual(Set(SettingsPane.allCases.map(\.title)).count, SettingsPane.allCases.count)
    }

    /// A misspelt symbol is a toolbar button with a label and nothing above it,
    /// and nothing at compile time says so.
    func testEveryTabHasAnIcon() {
        for pane in SettingsPane.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: pane.symbol, accessibilityDescription: nil), pane.rawValue)
        }
    }
}
