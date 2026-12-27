# Changelog

What changed in each App Store release of Ithaca. TestFlight builds in between are tagged `build/<n>`.

## [Unreleased]

## [1.0.5] - 2026-12-27

### Fixed
- Library Order can't overwrite an order it couldn't read, failed download and watch-state saves are retried, a stall during a paused resume shows loading, VoiceOver can bring the player controls back, and Athena's consent text names what it sends
- HDR and Dolby Vision 7 titles with 8-channel Atmos or ASS subtitles stay on AVPlayer, genre shelves and download artwork stop going missing, a frozen iOS picture reopens, and VLCKit moves to 3.7.5 on iOS

## [1.0.4] - 2026-12-21

### Fixed
- Scrubbing holds the target until the seek lands, the iOS bar drags relative to the playhead, and stall recovery keeps its position and waits out a pause

## [1.0.3] - 2026-12-16

### Added
- Apple TV tab bar is a floating glass bar that fits every tab and switches pages as focus moves; Pick Something gets its own tab; Discover uses binoculars
- Siri search and Describe It intents; Describe It box and Include Watched on Apple TV; remove from Continue Watching on library tabs; carousel rows are full-width focus sections
- 4K row on movie library tabs with Show All; bump build to 8; verified DTS-HD remux on Apple TV in docs

### Fixed
- A subtitle picked in an Atmos remux is saved to Plex, and the saved subtitle starts the next play
- Apple TV Settings no longer blanks when Seerr adds Discover; Recently Released rows sit under Recently Added; shorter Settings footers
- A show removed from Continue Watching stays off Home and the library tabs until it is played again

## [1.0.2] - 2026-12-03

### Added
- Hide libraries from Home, the Libraries tab and recommendations, set from Library Order
- Apple TV tab bar is a floating glass bar that fits every tab and switches pages as focus moves; Pick Something gets its own tab; Discover uses binoculars
- Siri search and Describe It intents; Describe It box and Include Watched on Apple TV; remove from Continue Watching on library tabs; carousel rows are full-width focus sections
- A 4K row on movie library tabs, after Recently Added, with Show All when one library supplies every title

### Fixed
- A subtitle picked in an Atmos remux is saved to Plex, and the saved subtitle starts the next play
- Apple TV Settings no longer blanks when Seerr adds Discover; Recently Released rows sit under Recently Added; shorter Settings footers
- A show removed from Continue Watching stays off Home and the library tabs until it is played again

## [1.0.1] - 2026-11-23

### Added
- IPhone Duo screenshots, and iPad layouts on the Duo's inner screen

### Fixed
- Athena gets only the viewer's token for its own Plex server; Athena and Seerr plain HTTP only on a confirmed home network; Athena consent per address; Library Order can't unpin a server that connected late; Seerr waits for the Plex session; a locked Keychain or state file is never read as empty

## [1.0] - 2026-11-21

The first App Store release.

