# How sleeve works

This document describes the planned experience. The first release targets macOS, with an English interface. It is for rating and organizing music, not playing it.

## Browse the library

Search the local library by artist or album. The library only shows releases the listener added. Searching the online catalog is a separate action.

- **Artists:** A grid of black-and-white portraits with replaceable photos. Each artist has an expanded, fixed-height list of saved albums that scrolls independently. Sort artists by display name, ignoring an initial *A*, *An* or *The*. Within each artist, sort by original release date, not reissue date.
- **Albums:** A grid of covers sortable by album grade, release date or date added.
- **Songs (proposed):** A separate view for browsing individual tracks across the library.

Hovering over an album in either view previews the cover and the current track ratings side by side. Albums can belong to multiple collections. Tracks can belong to multiple playlists.

## Rate a record

The original cover sits on the left. The track list scrolls independently on the right. Show track titles without numbers or durations. Keep all six sections visible, even when empty.

| Section | Order |
| --- | --- |
| S, A, B, C, D | Drag tracks across grades or reorder them within a grade. |
| ? | Keep unrated tracks in edition order, including tracks returned here. |

The listener can give the album its own grade at any point. Track ratings do not determine it. Both albums and tracks support notes. A PNG export lays out the artwork and ratings separately from the interactive view.

## The current rating

Every album has one current rating session. Each change saves immediately. Reopening the app or editing a rating on another day continues that session.

**Rate again** archives the session in **History** and immediately starts a fresh one. All cards, previews and sorting use the new session from the first moment. There is no draft, finish button or separate save step. History is available for comparison and never supplies a fallback grade.

| Action on a 13-track album | What the library shows |
| --- | --- |
| Choose Rate again | 0/13, unrated |
| Move three tracks out of ? | 3/13, in progress |
| Give the album an A | A, even with ten tracks left |
| Edit a track tomorrow | A, same session |
| Clear the album grade | Current track progress |

Track progress distinguishes unrated, in progress and fully rated records. Whenever the current session has an album grade, that grade takes precedence over the progress indicator.

## Editions and recordings

Add releases individually from the online catalog. All release types are eligible. Preview an edition's track list before adding it. One album entry groups its editions and shares one album grade across them.

The same recording shares a track grade across editions and albums, including compilations. Use recording identifiers rather than title matches. A remaster can share a recording; a live performance, demo or remix gets its own rating. Allow manual corrections to recording matches and metadata.

Choose artwork independently of the track list. Offer [MusicBrainz](https://musicbrainz.org/) for release metadata, [Cover Art Archive](https://coverartarchive.org/) for images, and a local file option. Use watermark-free covers at least 1000 pixels on each side.

## Local storage

Keep the SQLite database and saved images separate from the application bundle. The existing library must work offline. Support automatic backups and transfer of the full library in one archive. Cloud synchronization is outside the initial scope.

## Open design question

When starting fresh on one album, how should its unrated tracks interact with ratings shared by other releases? The new session must start clear without silently discarding work elsewhere.
