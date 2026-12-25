import Foundation

struct HelpTopic: Identifiable, Equatable {
    let id: String
    let title: String
    let summary: String
    let body: [String]
    let keywords: [String]
}

struct HelpShortcut: Identifiable, Equatable {
    let id: String
    let keys: String
    let action: String
    let context: String
}

struct HelpGlossaryEntry: Identifiable, Equatable {
    let term: String
    let definition: String
    let keywords: [String]
    var id: String { term }
}

struct HelpSearchResults: Equatable {
    let topics: [HelpTopic]
    let shortcuts: [HelpShortcut]
    let glossary: [HelpGlossaryEntry]
    var isEmpty: Bool { topics.isEmpty && shortcuts.isEmpty && glossary.isEmpty }
}

enum HelpSelection: Hashable {
    case topic(String)
    case shortcuts
    case glossary
}

enum HelpContent {
    static let topics: [HelpTopic] = [
        HelpTopic(
            id: "how-it-works",
            title: "How Mixper Works",
            summary: "Mixper has three places: the Track Library, Playlists, and Live. Prepare music in Edit Mode, then follow the Playlist in Live.",
            body: [
                "The Track Library holds your audio and its analysis.",
                "A Playlist arranges Playlist Entries into Walk-in, Main, and Walk-out.",
                "Open a Playlist to work in Edit Mode.",
                "Live follows the Playlist in order, is locked against stray clicks, and Hold to edit returns to Edit Mode."
            ],
            keywords: ["overview", "basics", "start", "workflow", "library", "playlist", "live", "edit mode"]
        ),
        HelpTopic(
            id: "track-library",
            title: "Track Library",
            summary: "Add music, organize it, and let Mixper prepare it for playback.",
            body: [
                "Use Import Audio Files (copies or references) or add a Source Folder: choose the folder first, then choose Copy files into Mixper or Use files where they are. Mixper scans and watches the folder for you.",
                "Mixper analyzes waveform, BPM, beat grid, and loudness in the Analysis Queue.",
                "A Library Folder classifies a Track, and a Track Comment is searchable. Drag a Track to a Library Folder to assign it.",
                "Deleting a Track keeps its audio and leaves unavailable Playlist entries that can be restored or relinked."
            ],
            keywords: ["tracks", "import", "source folder", "library folder", "analysis", "comment", "restore", "relink"]
        ),
        HelpTopic(
            id: "playlists",
            title: "Playlists",
            summary: "A Playlist is an ordered class: Walk-in, Main, and Walk-out.",
            body: [
                "Open a Playlist and use Add Tracks to add music.",
                "Choose Walk-in, Main, or Walk-out in the picker. Walk-in plays before class and Walk-out plays after; only Main counts toward Playlist duration and class time.",
                "Drag entries to reorder or use Move to Walk-in / Main / Walk-out.",
                "Joins shape transitions between consecutive entries.",
                "Auto Normalize evens out volume to about −16 LUFS."
            ],
            keywords: ["class", "entries", "reorder", "join", "transition", "normalize", "lufs", "walk-in", "walk-out", "main"]
        ),
        HelpTopic(
            id: "edits-and-cues",
            title: "Edits & Cues",
            summary: "Cues are notes on a Playlist Entry. Cuts & Volume (Edits) change playback without changing the audio file.",
            body: [
                "Cues sit at a point or range with text and an optional tag.",
                "A Hard Cut removes a source range from playback while the waveform stays visible.",
                "A Volume (Level) change adjusts loudness over a range or the whole track.",
                "Cue, Segment, Edit, and waveform positions use original track time, while playback and Live clocks use Effective Time after Hard Cuts.",
                "Segments belong to the Track and are shared by every Playlist using it.",
                "Joins connect consecutive entries — No transition (instant) starts the next entry immediately.",
                "Drag across the waveform to select a range, or use the inline Add actions in the annotation panel."
            ],
            keywords: ["cue", "edit", "hard cut", "level", "volume", "segment", "join", "source time", "effective time", "waveform", "annotation"]
        ),
        HelpTopic(
            id: "live",
            title: "Live",
            summary: "Live plays a Playlist in order with large glyph controls and protection against accidental changes.",
            body: [
                "Entering Live starts paused on the first playable entry; press Play to start.",
                "Restart, Next, Duck, and tracklist jumps use hold (look for the visible HOLD / Hold to jump labels).",
                "The waveform scrubber stays locked until unlocked.",
                "Hold to edit returns to Edit Mode.",
                "After playback has begun, Back or unlock asks before leaving.",
                "Help does not interrupt playback."
            ],
            keywords: ["playback", "performance", "locked", "glyph", "hold", "duck", "restart", "next", "scrubber"]
        ),
        HelpTopic(
            id: "first-launch",
            title: "First Launch Guide",
            summary: "The setup checklist on the Start Page is a short path to your first Live class.",
            body: [
                "The setup checklist on the Start Page is a short path to your first Live class: Add music, create a Playlist, add a Track with Add Tracks, then try Go Live. Dismiss the checklist if you prefer to explore; Help is always in the Help menu.",
                "If macOS warns that the app cannot be opened because it is from an unidentified developer, open System Settings → Privacy & Security, find the message about Mixper, click Open Anyway, and confirm. This is needed once per Mac for this non-notarized build.",
                "Download Audio installs the free audio tools Mixper needs on first use, with no extra setup. If a download tool fails to install, check your internet connection and retry from the Download Audio sheet."
            ],
            keywords: ["first launch", "setup", "checklist", "welcome", "gatekeeper", "open anyway", "privacy & security", "download audio", "first use", "tools"]
        )
    ]

    static let shortcuts: [HelpShortcut] = [
        HelpShortcut(
            id: "command-o",
            keys: "⌘O",
            action: "Import Audio Files…",
            context: "Outside Live"
        ),
        HelpShortcut(
            id: "space",
            keys: "Space",
            action: "Play or pause the selected Track",
            context: "Edit Mode, when no text field is focused"
        ),
        HelpShortcut(
            id: "up",
            keys: "↑",
            action: "Select the previous Playlist Entry",
            context: "Edit Mode, when no text field is focused"
        ),
        HelpShortcut(
            id: "down",
            keys: "↓",
            action: "Select the next Playlist Entry",
            context: "Edit Mode, when no text field is focused"
        ),
        HelpShortcut(
            id: "left",
            keys: "←",
            action: "Move the playhead back 5 seconds",
            context: "Edit Mode, when no text field is focused"
        ),
        HelpShortcut(
            id: "right",
            keys: "→",
            action: "Move the playhead forward 5 seconds",
            context: "Edit Mode, when no text field is focused"
        ),
        HelpShortcut(
            id: "command-question-mark",
            keys: "⌘?",
            action: "Open Mixper Help",
            context: "Anywhere, including Live"
        )
    ]

    static let glossary: [HelpGlossaryEntry] = [
        HelpGlossaryEntry(
            term: "Track",
            definition: "A local audio file in the Track Library, owning its metadata, analysis, and Segments.",
            keywords: ["audio file", "metadata", "analysis"]
        ),
        HelpGlossaryEntry(
            term: "Track Library",
            definition: "The complete collection of available Tracks.",
            keywords: ["library", "catalog"]
        ),
        HelpGlossaryEntry(
            term: "Source Folder",
            definition: "A configured folder whose audio files are imported into the Track Library.",
            keywords: ["watch folder", "import source", "folder"]
        ),
        HelpGlossaryEntry(
            term: "Library Folder",
            definition: "A flat classification label assigned to at most one Library Folder per Track for filtering the Track Library.",
            keywords: ["tag", "classification", "filter"]
        ),
        HelpGlossaryEntry(
            term: "Segment",
            definition: "A ranged highlight on a Track's waveform, such as a build-up or drop, shared by every Playlist that uses the Track.",
            keywords: ["highlight", "range", "waveform", "shared"]
        ),
        HelpGlossaryEntry(
            term: "Track Comment",
            definition: "Free-form notes attached to a Track, searchable alongside its metadata.",
            keywords: ["comment", "notes", "search"]
        ),
        HelpGlossaryEntry(
            term: "Play Count",
            definition: "The number of completed Live playbacks of a Track, mutable in the Track Inspector.",
            keywords: ["plays", "count", "inspector", "playback"]
        ),
        HelpGlossaryEntry(
            term: "Analysis Queue",
            definition: "The visible queue of background processing needed to make Tracks usable: waveform, BPM, beat grid, and loudness, plus Downloads progress.",
            keywords: ["analysis", "queue", "waveform", "bpm", "loudness", "downloads"]
        ),
        HelpGlossaryEntry(
            term: "Playlist",
            definition: "An ordered arrangement of Playlist Entries intended to be played in sequence, with a title and wall-clock duration.",
            keywords: ["class", "sequence", "duration"]
        ),
        HelpGlossaryEntry(
            term: "Playlist Entry",
            definition: "One Track's placement in one Playlist, owning its presentation fields, Cues, Edits, and Join.",
            keywords: ["entry", "item", "placement", "presentation"]
        ),
        HelpGlossaryEntry(
            term: "Main",
            definition: "A Playlist Entry that counts toward the Playlist's duration and class time remaining.",
            keywords: ["main entry", "class time", "duration"]
        ),
        HelpGlossaryEntry(
            term: "Walk-in",
            definition: "A Playlist Entry played before Main entries that does not count toward Playlist duration or class time remaining.",
            keywords: ["walk in", "warm up", "before class"]
        ),
        HelpGlossaryEntry(
            term: "Walk-out",
            definition: "A Playlist Entry played after Main entries that does not count toward Playlist duration or class time remaining.",
            keywords: ["walk out", "cool down", "after class"]
        ),
        HelpGlossaryEntry(
            term: "Unavailable Playlist entry",
            definition: "An entry whose Track was deleted or whose audio file is missing. It keeps its position, title snapshot, Cues, and Edits until removed or relinked.",
            keywords: ["tombstone"]
        ),
        HelpGlossaryEntry(
            term: "Cue",
            definition: "A Playlist Entry–bound instruction at a point or range, with text and an optional tag.",
            keywords: ["cue point", "note", "instruction", "tag"]
        ),
        HelpGlossaryEntry(
            term: "Edit",
            definition: "A Playlist Entry–bound, non-destructive audio change: a Hard Cut or Level.",
            keywords: ["non-destructive", "cut", "level", "change"]
        ),
        HelpGlossaryEntry(
            term: "Hard Cut",
            definition: "An Edit that removes a source-time span from playback while the source waveform remains visible in place under a gray zebra mark.",
            keywords: ["cut", "remove", "zebra", "playback"]
        ),
        HelpGlossaryEntry(
            term: "Volume (Level)",
            definition: "An Edit that changes gain over a range or a whole Playlist Entry.",
            keywords: ["level", "volume", "gain", "loudness"]
        ),
        HelpGlossaryEntry(
            term: "Join",
            definition: "The transition between consecutive Playlist Entries: a crossfade, fade out/in, or hard cut. No transition (instant) starts the next entry immediately.",
            keywords: ["transition", "crossfade", "fade", "hard cut", "no transition", "instant"]
        ),
        HelpGlossaryEntry(
            term: "Source Time",
            definition: "Time measured from the start of the Track's full audio file, used by Cues, Segments, Edits, and waveform positions.",
            keywords: ["original track time", "source audio", "absolute time"]
        ),
        HelpGlossaryEntry(
            term: "Effective Time",
            definition: "Time measured through a Playlist Entry's audible playback after Hard Cuts; playback, Live, and class clocks use Effective Time.",
            keywords: ["playback time", "wall time", "class clock"]
        ),
        HelpGlossaryEntry(
            term: "Effective Duration",
            definition: "A Playlist Entry's audible duration after Hard Cuts, before Join overlap.",
            keywords: ["audible duration", "duration", "hard cut"]
        ),
        HelpGlossaryEntry(
            term: "Edit Mode",
            definition: "The playlist workspace mode for arranging entries, applying Cues, Segments, Edits, and Joins, and previewing one entry.",
            keywords: ["workspace", "arrange", "preview", "mode"]
        ),
        HelpGlossaryEntry(
            term: "Live",
            definition: "The locked, glyph-centric playback mode that follows a Playlist in sequence using Effective Time.",
            keywords: ["playback", "performance", "locked", "glyph"]
        ),
        HelpGlossaryEntry(
            term: "Auto Normalize",
            definition: "A Playlist setting, on by default, that applies automatic per-entry loudness gain.",
            keywords: ["normalize", "normalization", "loudness", "gain"]
        ),
        HelpGlossaryEntry(
            term: "Brief",
            definition: "A short note shown during class for a Playlist Entry.",
            keywords: ["coaching note", "note", "class note", "brief"]
        ),
        HelpGlossaryEntry(
            term: "Subtext",
            definition: "A secondary line under a Playlist Entry title, e.g. Track 3 · 4 sets.",
            keywords: ["subtitle", "secondary line", "sets", "presentation"]
        )
    ]

    static func search(_ query: String) -> HelpSearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return HelpSearchResults(topics: topics, shortcuts: shortcuts, glossary: glossary)
        }

        let needle = normalize(trimmed)
        func matches(_ fields: [String]) -> Bool {
            fields.contains { normalize($0).contains(needle) }
        }

        return HelpSearchResults(
            topics: topics.filter { topic in
                matches([topic.title, topic.summary] + topic.body + topic.keywords)
            },
            shortcuts: shortcuts.filter { shortcut in
                matches([shortcut.keys, shortcut.action, shortcut.context])
            },
            glossary: glossary.filter { entry in
                matches([entry.term, entry.definition] + entry.keywords)
            }
        )
    }

    private static func normalize(_ text: String) -> String {
        text.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
    }
}
