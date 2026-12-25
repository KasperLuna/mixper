import XCTest
import AppKit
@testable import FitnessPlaylistApp

final class WorkspaceHotkeysTests: XCTestCase {
    func testArrowAndSpaceMapping() {
        XCTAssertEqual(WorkspaceHotkeys.command(keyCode: 126, modifiers: [], isTextInput: false), .previousEntry)
        XCTAssertEqual(WorkspaceHotkeys.command(keyCode: 125, modifiers: [], isTextInput: false), .nextEntry)
        XCTAssertEqual(WorkspaceHotkeys.command(keyCode: 123, modifiers: [], isTextInput: false), .seekBackward)
        XCTAssertEqual(WorkspaceHotkeys.command(keyCode: 124, modifiers: [], isTextInput: false), .seekForward)
        XCTAssertEqual(WorkspaceHotkeys.command(keyCode: 49, modifiers: [], isTextInput: false), .togglePlayPause)
    }

    func testTextInputAndModifiersAreIgnored() {
        XCTAssertNil(WorkspaceHotkeys.command(keyCode: 125, modifiers: [], isTextInput: true))
        XCTAssertNil(WorkspaceHotkeys.command(keyCode: 49, modifiers: [], isTextInput: true))
        XCTAssertNil(WorkspaceHotkeys.command(keyCode: 123, modifiers: [.command], isTextInput: false))
        XCTAssertNil(WorkspaceHotkeys.command(keyCode: 123, modifiers: [.option], isTextInput: false))
        XCTAssertNil(WorkspaceHotkeys.command(keyCode: 123, modifiers: [.control], isTextInput: false))
        XCTAssertEqual(WorkspaceHotkeys.command(keyCode: 49, modifiers: [.function], isTextInput: false), .togglePlayPause)
    }
}
