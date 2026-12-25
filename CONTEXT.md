# Fitness Playlist App

A macOS app for preparing and running fitness classes from local audio tracks: arranging playlists with coaching cues and audio edits, then following them in a locked live player.

## Language

### Library and tracks

**Track**:
A local audio file in the Track Library, owning its metadata, analysis, and Segments.
_Avoid_: Song (for the library object)

**Track Library**:
The complete collection of available Tracks.
_Avoid_: Library (unqualified), catalog

**Source Folder**:
A configured folder whose audio files are imported into the Track Library.
_Avoid_: Watch folder, import source

**Segment**:
A ranged highlight on a Track's waveform, such as a build-up or drop, shared by every Playlist that uses the Track.
_Avoid_: Block, cue range, section

**Analysis Queue**:
The visible queue of background processing needed to make Tracks usable: waveform, BPM, beat grid, and loudness, plus Downloads progress.
_Avoid_: Job queue, scanner

**Library Folder**:
A flat classification label assigned to at most one Library Folder per Track for filtering the Track Library.
_Avoid_: Tag, playlist folder, directory

**Track Comment**:
Free-form notes attached to a Track, searchable alongside its metadata.
_Avoid_: Note (unqualified), lyric

**Play Count**:
The number of completed Live playbacks of a Track, mutable in the Track Inspector.
_Avoid_: Plays, last played

### Playlists and entries

**Playlist**:
An ordered arrangement of Playlist Entries intended to be played in sequence, with a title and wall-clock duration.
_Avoid_: Class (when referring to the data object)

**Playlist Entry**:
One Track's placement in one Playlist, owning its presentation fields, Cues, Edits, and Join.
_Avoid_: Song, playlist item, occurrence

**Main**:
A Playlist Entry that counts toward the Playlist's duration and class time remaining.
_Avoid_: Class track, regular track

**Walk-in**:
A Playlist Entry played before Main entries that does not count toward Playlist duration or class time remaining.
_Avoid_: Intro (unqualified)

**Walk-out**:
A Playlist Entry played after Main entries that does not count toward Playlist duration or class time remaining.
_Avoid_: Outro (unqualified)

**Tombstone**:
A Playlist Entry whose Track is unavailable because the Track was deleted from the Track Library or its source file is missing; it keeps its position, snapshot title, Cues, and Edits until explicitly removed or relinked.
_Avoid_: Missing row, placeholder

### Annotations and edits

**Cue**:
A Playlist Entry–bound instruction at a point or range, with text and an optional tag.
_Avoid_: Note (for the whole cue), section, Segment

**Edit**:
A Playlist Entry–bound, non-destructive audio change: a Hard Cut or Level.
_Avoid_: Trim (unqualified), cut (for Level)

**Hard Cut**:
An Edit that removes a source-time span from playback while the source waveform remains visible in place under a gray zebra mark.
_Avoid_: Trim, trim cut

**Level**:
An Edit that changes gain over a range or a whole Playlist Entry.
_Avoid_: Normalization, volume

**Join**:
The transition between consecutive Playlist Entries: a crossfade, fade out/in, or hard cut.
_Avoid_: Transition, crossfade (for the whole Join)

**Source Time**:
Time measured from the start of a Track's source audio; Cues, Segments, Edits, and waveform positions use Source Time.
_Avoid_: Real time, absolute time

**Effective Time**:
Time measured through a Playlist Entry's audible playback after Hard Cuts; playback, Live, and class clocks use Effective Time.
_Avoid_: Playback time, wall time

**Effective Duration**:
A Playlist Entry's audible duration after Hard Cuts, before Join overlap.
_Avoid_: Cut duration

### Playback and modes

**Edit Mode**:
The playlist workspace mode for arranging entries, applying Cues, Segments, Edits, and Joins, and previewing one entry.
_Avoid_: Build mode, builder

**Live**:
The locked, glyph-centric playback mode that follows a Playlist in sequence using Effective Time.
_Avoid_: Player, kiosk (unqualified)

**Auto Normalize**:
A Playlist setting, on by default, that applies automatic per-entry loudness gain.
_Avoid_: Normalization, auto-level
