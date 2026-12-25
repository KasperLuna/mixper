import XCTest
@testable import Mixper

final class HelpContentTests: XCTestCase {
    func testTopicsHaveExactIDsTitlesSummariesAndBodies() {
        XCTAssertEqual(
            HelpContent.topics.map(\.id),
            ["how-it-works", "track-library", "playlists", "edits-and-cues", "live", "first-launch"]
        )
        XCTAssertEqual(
            HelpContent.topics.map(\.title),
            [
                "How Mixper Works",
                "Track Library",
                "Playlists",
                "Edits & Cues",
                "Live",
                "First Launch Guide"
            ]
        )
        XCTAssertEqual(
            HelpContent.topics.first { $0.id == "how-it-works" }?.summary,
            "Mixper has three places: the Track Library, Playlists, and Live. Prepare music in Edit Mode, then follow the Playlist in Live."
        )
        XCTAssertEqual(
            HelpContent.topics.first { $0.id == "track-library" }?.summary,
            "Add music, organize it, and let Mixper prepare it for playback."
        )
        XCTAssertEqual(
            HelpContent.topics.first { $0.id == "playlists" }?.summary,
            "A Playlist is an ordered class: Walk-in, Main, and Walk-out."
        )
        XCTAssertEqual(
            HelpContent.topics.first { $0.id == "edits-and-cues" }?.summary,
            "Cues are notes on a Playlist Entry. Cuts & Volume (Edits) change playback without changing the audio file."
        )
        XCTAssertEqual(
            HelpContent.topics.first { $0.id == "live" }?.summary,
            "Live plays a Playlist in order with large glyph controls and protection against accidental changes."
        )
        XCTAssertEqual(
            HelpContent.topics.first { $0.id == "first-launch" }?.summary,
            "The setup checklist on the Start Page is a short path to your first Live class."
        )
    }

    func testAllTopicsShortcutsAndGlossaryEntriesAreNonEmpty() {
        XCTAssertEqual(HelpContent.topics.count, 6)
        for topic in HelpContent.topics {
            XCTAssertFalse(topic.title.isEmpty)
            XCTAssertFalse(topic.summary.isEmpty)
            XCTAssertFalse(topic.body.isEmpty)
            XCTAssertFalse(topic.keywords.isEmpty)
            XCTAssertTrue(topic.body.allSatisfy { !$0.isEmpty })
        }

        XCTAssertEqual(HelpContent.shortcuts.count, 7)
        for shortcut in HelpContent.shortcuts {
            XCTAssertFalse(shortcut.id.isEmpty)
            XCTAssertFalse(shortcut.keys.isEmpty)
            XCTAssertFalse(shortcut.action.isEmpty)
            XCTAssertFalse(shortcut.context.isEmpty)
        }
        XCTAssertEqual(Set(HelpContent.shortcuts.map(\.id)).count, HelpContent.shortcuts.count)

        XCTAssertFalse(HelpContent.glossary.isEmpty)
        for entry in HelpContent.glossary {
            XCTAssertFalse(entry.term.isEmpty)
            XCTAssertFalse(entry.definition.isEmpty)
        }
        XCTAssertEqual(Set(HelpContent.glossary.map(\.id)).count, HelpContent.glossary.count)
    }

    func testRequiredGlossaryTermsArePresent() {
        let terms = Set(HelpContent.glossary.map(\.term))
        let required: Set<String> = [
            "Track", "Track Library", "Source Folder", "Library Folder", "Segment",
            "Track Comment", "Play Count", "Analysis Queue", "Playlist",
            "Playlist Entry", "Main", "Walk-in", "Walk-out",
            "Unavailable Playlist entry", "Cue", "Edit", "Hard Cut",
            "Volume (Level)", "Join", "Source Time", "Effective Time",
            "Effective Duration", "Edit Mode", "Live", "Auto Normalize",
            "Brief", "Subtext"
        ]
        XCTAssertTrue(required.isSubset(of: terms), "Missing: \(required.subtracting(terms))")

        let unavailable = HelpContent.glossary.first { $0.term == "Unavailable Playlist entry" }
        XCTAssertEqual(
            unavailable?.definition,
            "An entry whose Track was deleted or whose audio file is missing. It keeps its position, title snapshot, Cues, and Edits until removed or relinked."
        )
        XCTAssertEqual(unavailable?.keywords, ["tombstone"])

        let sourceTime = HelpContent.glossary.first { $0.term == "Source Time" }
        XCTAssertTrue(sourceTime?.keywords.contains("original track time") == true)
        XCTAssertTrue(sourceTime?.definition.contains("start of the Track") == true)

        let level = HelpContent.glossary.first { $0.term == "Volume (Level)" }
        XCTAssertTrue(level?.keywords.contains("level") == true)
        XCTAssertTrue(level?.keywords.contains("volume") == true)

        let join = HelpContent.glossary.first { $0.term == "Join" }
        XCTAssertTrue(join?.definition.contains("No transition (instant)") == true)

        let brief = HelpContent.glossary.first { $0.term == "Brief" }
        XCTAssertEqual(brief?.definition, "A short note shown during class for a Playlist Entry.")

        let subtext = HelpContent.glossary.first { $0.term == "Subtext" }
        XCTAssertEqual(subtext?.definition, "A secondary line under a Playlist Entry title, e.g. Track 3 · 4 sets.")
    }

    func testShortcutsMatchVerifiedCommands() {
        XCTAssertEqual(
            HelpContent.shortcuts.map(\.keys),
            ["⌘O", "Space", "↑", "↓", "←", "→", "⌘?"]
        )
        XCTAssertEqual(
            HelpContent.shortcuts.map(\.action),
            [
                "Import Audio Files…",
                "Play or pause the selected Track",
                "Select the previous Playlist Entry",
                "Select the next Playlist Entry",
                "Move the playhead back 5 seconds",
                "Move the playhead forward 5 seconds",
                "Open Mixper Help"
            ]
        )
        XCTAssertEqual(
            HelpContent.shortcuts.map(\.context),
            [
                "Outside Live",
                "Edit Mode, when no text field is focused",
                "Edit Mode, when no text field is focused",
                "Edit Mode, when no text field is focused",
                "Edit Mode, when no text field is focused",
                "Edit Mode, when no text field is focused",
                "Anywhere, including Live"
            ]
        )
    }

    func testSearchFindsByTopicBodyShortcutAndGlossaryKeyword() {
        let hardCut = HelpContent.search("Hard Cut")
        XCTAssertTrue(hardCut.topics.contains { $0.id == "edits-and-cues" })

        let space = HelpContent.search("Space")
        XCTAssertTrue(space.shortcuts.contains { $0.keys == "Space" })

        let tombstone = HelpContent.search("tombstone")
        XCTAssertTrue(tombstone.glossary.contains { $0.term == "Unavailable Playlist entry" })
        XCTAssertFalse(tombstone.glossary.contains { $0.term == "Track" })

        let nonsense = HelpContent.search("zzzz-no-such-help-term")
        XCTAssertTrue(nonsense.isEmpty)
    }

    func testSearchTrimsAndIgnoresCaseAndDiacritics() {
        let empty = HelpContent.search("   \n\t ")
        XCTAssertEqual(empty.topics, HelpContent.topics)
        XCTAssertEqual(empty.shortcuts, HelpContent.shortcuts)
        XCTAssertEqual(empty.glossary, HelpContent.glossary)

        let all = HelpContent.search("")
        XCTAssertEqual(all.topics, HelpContent.topics)
        XCTAssertEqual(all.shortcuts, HelpContent.shortcuts)
        XCTAssertEqual(all.glossary, HelpContent.glossary)

        let trimmed = HelpContent.search("  space  ")
        XCTAssertTrue(trimmed.shortcuts.contains { $0.keys == "Space" })

        let cased = HelpContent.search("HARD CUT")
        XCTAssertTrue(cased.topics.contains { $0.id == "edits-and-cues" })

        let diacritic = HelpContent.search("Cües")
        XCTAssertTrue(diacritic.topics.contains { $0.id == "edits-and-cues" })
    }

    func testFirstLaunchGuideCoversGatekeeperAndDownloadAudioWithoutTerminalInstructions() {
        let firstLaunch = HelpContent.topics.first { $0.id == "first-launch" }
        XCTAssertNotNil(firstLaunch)
        let combined = ([firstLaunch?.summary ?? ""] + (firstLaunch?.body ?? [])).joined(separator: "\n")
        XCTAssertTrue(combined.contains("Open Anyway"))
        XCTAssertTrue(combined.contains("Privacy & Security"))
        XCTAssertTrue(combined.contains("Download Audio"))
        XCTAssertTrue(combined.contains("first use"))
        XCTAssertTrue(combined.contains("System Settings → Privacy & Security"))
        XCTAssertFalse(combined.lowercased().contains("brew"))
        XCTAssertFalse(combined.lowercased().contains("homebrew"))
        XCTAssertFalse(combined.lowercased().contains("terminal"))
    }
}
