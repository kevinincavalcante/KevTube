## Changelog

### v0.10.3

###### KevTune

- The full player's More sheet, MeetTube-style: the playback speed lost its two oversized chip rows for one compact scrollable pill row, and a "Ir para" section (after a divider, with the name as detail) opens the album and the artist pages straight from the playing song - same as MeeTune's Open album / Open artist rows.

### v0.10.3

###### KevTune

- Favorite artists is now account-linked, matching InterTune for real: the heart on the artist page subscribes to (or unsubscribes from) the artist's channel on the signed-in YouTube Music account (InnerTube subscription/subscribe with Web cookies, TV OAuth2 fallback), the state is read from the page's own subscribe button and invalidates the page cache on toggle - so favoriting here shows up in the YouTube Music app and vice versa. The library needed no new section: its existing account-driven "Artistas" shelf already lists every followed artist.

### v0.10.3

###### KevTube

- Fixed the channel's Livestreams tab rendering dead rows: its generic video-list branch built cards without an onTap, so live streams could not be opened. They now use the same tap contract as the Videos tab (WatchBloc basic details + watch route), with the uploader's channel id resolved from the item.

### v0.10.3

###### KevTube

- MeetTube-style channel page header: one anonymous InnerTube WEB browse enriches the channel with the pieces NewPipe's extractor cannot give as text - the @handle, the localized subscriber line ("12,7 mi de inscritos" instead of the broken "12 assinantes"), the video-count line ("1,1 mil vídeos") and the channel's short bio (tap to expand). The header was redesigned around it: big round avatar, name + verified badge, meta line, and a wide subscribe pill that mirrors the toggle to the signed-in account (TV OAuth2 / FUTO cookies) the same way the watch page does.

###### KevTune

- Fixed the subscriptions screen blinking like a refresh loop while the signed-in account's channels were being pulled: the import no longer fires a bloc event per channel (each one flashed the full-screen skeleton and triggered a Home feed re-fetch); all missing channels are resolved (capped at 200 per pass instead of 25, so a large account catches up in one pass instead of drip-feeding 25 per visit) and the list swaps in a single emission. The skeleton also only shows while there is nothing to display yet, instead of on every list update.

###### KevTune

- MeetTube behavior: tapping the artist name in the full player now opens the artist's page (pushed over the player — back returns to the music), using the artist browseId YouTube already ships with the track's byline; when a track has no artist link, the name stays plain text.

- Fixed the full player's "Voltar para capa" handle sitting behind the status bar whenever the Lyrics or Up Next panel was open: the modal route strips the top system-bar padding when useSafeArea is false, so the ambient status-bar inset is now restated into the player (Flutter's own recommended approach), pushing the handle and the first queue rows into the visible area.

- Artist (and album/playlist) pages got the MeetTube treatment: the section chips from YouTube Music (Tudo / Álbuns / Singles e EPs / Vídeos...) now render as a filter row under the header and browse the artist in place; a MeetTube-style "Find in songs" field filters the song rows live as you type; the header action row is now circular (shuffle glass / accent play disc / search / save) like MeetTube's; and every song shelf shows "Ver tudo" (Show all) when YouTube exposes a "more" endpoint, opening that section as a full page.

- Network-death recovery, MeetTube-style: when the connection drops mid-track (or a track is started offline), the engine now keeps retrying its own resolve every 15s instead of showing "Sem conexão DNS — toque em play", and resumes automatically from where the track cut off the moment the network is back — however long the outage lasts. The full player shows a gentle "Sem internet. A música volta sozinha…" notice with a spinner while waiting; hard errors stay only for genuinely unplayable tracks.

- Back on the KevTune home tab (startup mode set to KevTune) now minimizes the app the Spotify/Amazon Music way: playback keeps running with sound and the media notification keeps its controls, and the app's state is preserved for when it is reopened. Ending playback happens only when the user swipes the app away from Recents (the task-removed path stops the audio service).

- Back on the KevTune home tab (startup mode set to KevTune) now tears down playback through the audio_service handler — controller state, queue and the media notification — before closing the app. Stopping only the raw audio channel left the foreground media session "playing": the audio cut, but progress kept ticking and the notification stayed, making the app look like it kept playing muted.

- KevTune search now records queries in the profile's search history and applies the same MeetTube-style merge as the main search: matching past searches lead the typed suggestions (all of them when the suggest request fails), the history entries are drawn with a clock icon, and an empty field lists the recent searches instead of the placeholder.

###### Search

- Signed-in suggestion reads now carry the FUTO web-session cookies (the same suggestqueries call the YouTube web dropdown makes), so the account's recent searches from any device surface at the top of KevTube's suggestions when the SmartTube service is active. Signed out (or when the cookie read or parse fails), the anonymous suggest call answers exactly as before.
- Search suggestions now lead with the profile's past searches, MeetTube-style: typing a query shows the matching recent searches first (up to 3 when the server also answered, all of them when it did not), followed by the server suggestions without duplicates. When the suggest request fails outright — offline or blocked — the matching history is the only list shown instead of an empty field. Applies to every service (GrayJay/SmartTube/Invidious/Piped).

###### Home

- Fixed the channel name still hidden on Home feed cards even when the feed provides it: the whole channel row was gated on the card carrying a channel id, which the TV Home tiles omit. The row now renders whenever a channel name exists — navigation and the subscribe button only appear when there is a real channel id to act on.
- Fixed the Home feed cards losing the channel name and the relative upload date while showing the view count twice ("6,6 mi visualizações • 6,6 mi de visualizações…"): TV Home tiles merge views and age into a single stats line ("6,6 mi de visualizações · há 4 dias"), and the tile parser handed that whole line to the date slot and could fall back to it as the channel name. The line is now split into atomic parts and classified — the date slot only accepts an age string ("há 4 dias"), the author never falls back to a stats line, and a view-count-looking value can no longer take the date slot on any feed item (Home, Shorts, related, channel). A channel-id fallback for tiles without a menu restores the channel row.

###### Watch

- Fixed the view count missing on the video screen while signed in with the SmartTube TV OAuth2 login: the TV player response carries no `videoDetails.viewCount`, and the watch-page metadata merge (title, likes, upload date, related) never hydrated it either — so the row showed only the upload date. The count is now parsed from the watch page ("23M views" / "3,2 mil visualizações") whenever the player answer has none, and an overflowing count above 2.1 billion no longer wraps into a hidden value.

###### Player

- Fixed a regression that broke playback for days at a time: YouTube started serving the player-script URL (`PLAYER_JS_URL`) as a relative path (`/s/player/...`), which the SmartTube engine persisted verbatim. OkHttp rejected that scheme-less URL before any network request, so every script-dependent client (signed-in WEB_SAFARI, TV, TV_TIZEN, WEB, WEB_EMBED) failed instantly as `transport_failed` and only the anonymous VISIONOS/ANDROID_VR pool was left — exactly the pool YouTube bot-checks ("confirm you're not a bot") or serves media that the CDN then rejects with HTTP 403. The URL is now normalized to an absolute https form, and a legacy relative value already saved on the device is migrated on the first load.
- The media probe that guards against CDN-rejected answers (HTTP 403 on every format of a client) now retries once before declaring a network hiccup "inconclusive"; a single transient reset no longer lets a doomed answer through to the player.
- Diagnostics: every failed client attempt now reports the exception class next to the error code (e.g. `WEB_SAFARI:transport_failed[IllegalArgumentException]`), in both the in-app log and the response payload, so the next transport-level failure is a one-line diagnosis instead of a week-long hunt.
- Login cookies captured from the FUTO/GrayJay sign-in are now validated against the HTTP header rules OkHttp enforces (token characters for names, printable ASCII for values) at every point they enter a request — a single malformed cookie used to poison the whole Cookie header, which surfaces as instant transport failures on every signed-in request. Malformed entries are dropped (and counted in the log; values are never logged).

###### Fallbacks

- GrayJay JS failures no longer lose their error message: when a thrown error has a stack trace, the message is now reported with it (QuickJS stacks don't embed it), so plugin failures during playback fallback show what actually broke instead of a bare stack.

- Rotating the phone to landscape now opens fullscreen automatically, YouTube-style, and rotating back to portrait closes it again. Manual fullscreen (button) keeps the previous locked-landscape behaviour.
- The automatic fullscreen is skipped while Picture-in-Picture is active, while no streams are resolved yet, and when the player is showing an error.
- Closing the Picture-in-Picture window (X / swipe-away) now ends the video instead of leaving it playing invisible in the background.
- While a cold-start stream is still resolving (the first video can take ~20s warming up the engine), the player area now shows the video thumbnail behind the spinner in 16:9 instead of a plain black box, and the channel row (avatar, name, verified badge, subscribe button) renders right away from the tap-time info. Views, likes and related videos still show the skeleton until the watch payload arrives.
- Cold-start playback experiment: BotGuard PoTokens minted during a session are now persisted alongside the plugin state (capped at 2h validity) and restored on the next launch, so the BotGuard VM usually doesn't need to re-initialize before the first video. If a restored token is rejected, it's discarded automatically and the next attempt initializes BotGuard normally. The background cipher warm-up now starts right after the Home feed loads instead of on a fixed timer.
- New **SmartTube** YouTube service (Android, in Settings → YouTube service): playback extraction now runs on the MediaServiceCore engine (the same core behind the SmartTube/LiTube players) — multi-client player requests, native cipher solving and BotGuard PoTokens hosted in hidden WebViews — instead of the GrayJay plugin, so the first video after a cold start begins in a few seconds. Home, search, comments, channels and your FUTO login keep using GrayJay, whichever service is selected.
- Comments in another language can now be translated on-device (ML Kit): a Translate button appears under foreign-language comments; the first tap downloads that language pair once, then translation runs fully offline — comment text never leaves the phone. Toggle in Settings → Video → Translate comments (on by default).
- Faster cold starts: search suggestions no longer pile up behind each other on the engine queue (only the latest query runs; stale ones are coalesced away), and the personalized Home feed is now cached on disk — reopening the app renders the last feed instantly and refreshes it in the background instead of showing a skeleton.
- Live streams now have a proper live-chat panel: when a video is live, the Comments button becomes "Live chat" and opens the real-time chat (polled from the MediaServiceCore engine with server-driven pacing, auto-scroll that un-sticks when you scroll up, superchat/member badges) instead of the comments section. Read-only for now; sending messages needs a signed-in SmartTube session.

### v0.10.2

###### Improvements

- Upload dates and comment timestamps now show YouTube-style relative text ("2 hours ago", "9 days ago" / "há 9 dias") instead of the raw date format. Applied everywhere the date appears: search, trending, watch, related videos, channels, home, playlists, comments and Shorts.
- Relative dates are translated in all 12 app languages, with correct plural forms (Russian, Ukrainian, Polish and Arabic included). The "(edited)" marker on comments is translated too.
- All the timestamp shapes the extractors deliver (ISO dates, epoch seconds, and YouTube's own English relative text) are normalized into the app language. Unparseable placeholders such as "0" are hidden, and already-relative or live markers ("Streaming", "Ao vivo") pass through untouched.

### v0.10.1

###### Improvements

- **Ukrainian** is now available, thanks to draskold.
- Arabic, Chinese, French, Japanese, Korean, Malayalam, Polish, Portuguese, Russian and Turkish are now fully translated (previously around 16% each). Turkish includes the latest community translations from Crowdin.
- Playback now pauses for phone calls and other apps' audio, and when headphones or Bluetooth disconnect.
- About 100 remaining hard-coded texts (backup, player controls, update dialog, instance picker and more) can now be translated.
- Player settings (speed, quality, captions, audio track, resize, loop, skip silence, volume boost) can now be translated.
- Added Taiwan and Puerto Rico, both supported by YouTube, to the region list. Palestine is also selectable, though YouTube doesn't offer region-specific charts for it, so category chips stay empty there.

###### Removed

- The Music and Movies & Shows chips on Home are hidden: YouTube Charts, which both use, currently returns nothing. They'll return once NewPipe Extractor is fixed.

###### Privacy

- Removed four unused storage and media permissions (READ_MEDIA_VIDEO, READ_MEDIA_AUDIO, READ_MEDIA_IMAGES, READ_EXTERNAL_STORAGE). Downloads are kept in the app's own storage, so opening them needs no permission.

###### Build

- The Flutter version used for releases (3.47.1) is now declared in `pubspec.yaml`, and CI reads it from there.
- Release builds are now reproducible: the build-id is stripped from the `jni` native library, and unsigned release builds no longer fail (CI still verifies the signature).

### v0.10.0

###### Redesign

- **New look ("Kinetic Obsidian")**: Montserrat typography, refreshed light/dark/OLED palettes, and a floating glass navigation bar with four tabs: Home, Shorts, Subscriptions, Library.
- **Home**: Hero card for the top video, a Continue Watching row, and category chips (Music, Movies & Shows, Gaming, Podcasts, Live). The header hides while you scroll down.
- **Shorts tab**: A dedicated Shorts feed built from your subscribed channels' Shorts.
- **Library**: Saved, History, Downloads (with storage used) and Playlists in one place, plus watch stats.
- **Subscriptions**: Channel grid/list, a videos feed with All / Today / Live filters.
- **Settings**: Reorganised into cards, with a quick profile switcher. Opened from the profile button on Home.
- **Update checker**: Get notified in the app when a new release is available.

###### Player

- Redesigned controls: centered rewind / play-pause / forward, time with a quality pill, full-width seek bar, and a chapter strip in fullscreen.
- Shorts: hold to play at 2x, quality picker moved into the side action rail, and a redesigned quality sheet.
- All playback now runs on the native ExoPlayer for every backend (media_kit removed), giving a smaller APK and faster startup.

###### Comments

- Cleaner, flat comment threads on the watch screen and in Shorts, following your theme (including Dynamic Color). The replies sheet shows the original comment.

###### Fixes

- Fixed fullscreen video turning black while audio kept playing.
- Fixed play/pause taps sometimes being ignored, and a pause during buffering looking unresponsive.
- Fixed Shorts title, channel and buttons being hidden behind the navigation bar.
- Fixed "-1 views" / "No date" on category feeds, HTML entities like `&apos;` in comments, and the Home header icon alignment.
- Fixed the hard-edged band under the watch screen's ambient glow and aligned the watch page sections to one margin.
- Library now follows OLED Black / Dynamic Color backgrounds, and the Dark theme's app bar matches its background.

###### Removed

- **Google Cast** has been removed. FluxTube no longer depends on Google Play Services.
- Piped and YouTube Explode are hidden from the service picker while their public instances/APIs are broken. NewPipe (recommended) and Invidious remain.

###### Build & Dependencies

- Updated NewPipe Extractor to v0.27.1 (updated YouTube n-sig parsing; removes broken Android/iOS clients).
- Removed unused dependencies and dead code.

### v0.9.3

###### New Features

- **Google Cast Support**: Cast videos to Chromecast devices directly from the player (Android).
- **Playback Queue**: Unified "up next" queue with shuffle, clear, and remove — accessible from the player and auto-populated from related videos.
- **Local Playlists**: Create, rename, and delete playlists; save videos to a playlist or play them all, from the channel video list or player.
- **Video Chapters**: Chapter markers on the seek bar, parsed from video descriptions.
- **Sleep Timer**: Stop playback after a set number of minutes or at the end of the current video.
- **New Upload Notifications**: Get notified when a subscribed channel uploads a new video.
- **Debug Console**: In-app log viewer for troubleshooting, with share and clear options.

###### Player & Comments

- Added a Queue button to the player controls overlay.
- Long-press options on video cards now include Play Next, Add to Queue, and Save to Playlist.
- Improved live stream URL handling and error reporting for HLS streams.

###### Build & Dependencies

- Updated NewPipe Extractor to v0.26.5 (fixes YouTube playlist continuations, adds edited-comment detection).

### v0.9.2

###### Playback Improvements

- Added a playback queue controller to keep playback state more consistent across navigation and player surfaces.
- Improved NewPipe ExoPlayer integration for native Android playback.
- Refined stream resolution and quality handling for NewPipe playback.
- Improved global player and PiP behavior when moving between watch screens and app navigation.

###### UI & Reliability

- Added a shared thumbnail image widget for more consistent thumbnail loading and fallback behavior.
- Refined watch screen layouts, related video sections, comments, and player overlays across supported backends.
- Improved video data loading and source handling across channel, playlist, search, trending, and watch flows.

###### Release & Build

- Added GitHub Actions workflow to build signed Android APKs on the main branch.
- Added automated draft GitHub releases with universal and split APK artifacts.
- Added signing certificate verification in CI to prevent accidental releases with the wrong Android key.

### v0.9.0

###### New Features

- **Download System**: Full video/audio download support with quality selection, progress tracking, and notification updates.
  - Download videos in multiple qualities (up to 4K)
  - Download audio-only (MP3/AAC)
  - FFmpeg merging for high-quality video+audio streams
  - Download notifications with thumbnails and progress
  - "Save to Device" option to copy downloads to public storage (Movies/Music folders)
  - **All YouTube services supported** (NewPipe Extractor, Piped, Invidious, Explode)
- **Background Playback**: Continue listening when app is minimized with full notification controls.
  - Play/pause, seek forward/backward from notification
  - Media session integration for headphone/car controls
  - Track metadata and thumbnail in notification
- **Android System Picture-in-Picture**: Native PiP support.
  - Auto-enters PiP when pressing home while video is playing
  - Shows only video player in PiP window (no app UI)
  - Configurable in settings (enable/disable auto-PiP)
- **Audio Selection Supported**: You can now switch between audio tracks when multiple tracks are available (NewPipe Extractor and Piped).
- **Database Migration**: Migrated from Isar to Drift (SQLite) for better reliability and performance.
- **SponsorBlock Integration**: Automatically skip sponsored segments, intros, outros, and more. Configurable categories in settings.
- **Multiple User Profiles**: Create separate profiles with isolated subscriptions, history, and saved videos. Switch instantly between profiles.
- **NewPipe-Compatible Backup/Restore**: Export and import data as NewPipe-compatible ZIP files. Selective import options for subscriptions, history, and saved videos.
- **Deep Linking & Share Intent**: Open YouTube links directly in FluxTube from browsers or share menu. Supports watch URLs, shorts, channels, and @handles.
- **NewPipe Extractor**: Native YouTube extraction without third-party instances. Recommended service for best reliability.
- **Channel Page Tabs**: Browse Videos, Shorts, and Playlists separately on channel pages.
- **Playlist Support**: View and browse YouTube playlists.
- **Search History**: Save and manage search queries with privacy controls.
- **Comment Replies**: Fetch and view nested comment replies (NewPipe backend).

###### Video Player Enhancements

- **Unified MediaKit Player**: Consolidated video player across all backends for consistency.
- **Video Fit Modes**: Choose from Contain, Cover, Fill, Fit Width, or Fit Height.
- **Audio Selection Supported**: Switching audio tracks.
- **Customizable Skip Interval**: Double-tap to skip 5, 10, 15, 30, or 60 seconds.
- **Subtitle Size Settings**: Adjust subtitle size (Small, Medium, Large, Extra Large).
- **Live Stream Support**: Improved handling and UI for live streams.
- **Player Controls Overlay**: Redesigned with better gestures and visual feedback.

###### Settings & Privacy

- **Distraction-Free Mode**: Hide comments and/or related videos from watch screen.
- **Open Links in Browser**: Option to open external links in system browser.
- **Home Feed Mode**: Choose between Auto, Subscriptions Only, or Trending Only.
- **Search History Privacy**: Enable/disable search history saving and visibility.
- **Disable PiP Option**: Turn off picture-in-picture if not needed.
- **Auto-PiP Setting**: Enable/disable automatic PiP when leaving app.

###### Library & Saved Videos

- **Redesigned Library Screen**: Unified interface for saved videos and history.
- **Bulk Selection**: Select multiple videos for batch deletion.
- **Sorting Options**: Sort by date added, title, or duration.
- **Search Within Library**: Find saved videos quickly.
- **Downloads Screen**: View and manage all downloads with type badges (Video/Audio/Video+Audio).

###### Improvements

- **Auto-Check Instances**: Automatic failover when an instance becomes unavailable.
- **Improved Error Handling**: Inline error widgets with retry and instance switching.
- **Better Search UX**: Improved suggestions, fixed shorts thumbnails.
- **Thumbnail Quality**: Higher resolution thumbnails for NewPipe.
- **12 Language Updates**: Updated translations with 80+ new strings.
- **Performance Optimizations**: Faster loading, reduced memory usage.
- **Animation System**: New smooth animations for lists and transitions.
- **Multi-threaded Downloads**: Faster download speeds with CPN parameter optimization.

###### Bug Fixes

- Fixed video player dispose error when navigating away.
- Fixed search suggestions UI glitches.
- Fixed shorts thumbnail aspect ratios.
- Fixed channel navigation issues.
- Fixed comments loading states.
- Fixed video loading lag.
- Fixed player readiness checks and audio track synchronization.
- Fixed multiple shorts playing simultaneously when scrolling.
- Fixed "Like"/"Dislike" showing "-1" when counts unavailable.
- Fixed FlutterJNI crash on app exit.
- Fixed audio as primary source for merging streams.

###### Technical Changes

- Migrated database from Isar to Drift (SQLite).
- Added audio_service for background playback.
- Added native Android PiP via method channel.
- Created stream helpers for all YouTube services (Piped, Invidious, Explode).
- Removed legacy OmniPlayer and iframe player implementations.
- Removed redundant PiP player variants.
- Removed unused code and files (dash_manifest_generator, settings_db).
- Added user preferences tracking infrastructure.
- Updated dependencies (media_kit, drift, freezed, etc.).
- Added Kotlin NewPipe handler for native stream extraction.

###### Note

- Some legacy settings may need to be reconfigured after update.
- Downloads require storage permission on Android.

### v0.8.3

- The signing key was changed to the previous one.

### v0.8.2

- Changed the Piped API to primary.
- Added history listing based on time.
- Added French and Polish languages.
- Minor improvements.

### v0.8.1

- Added Arabic, Japanese and Korean Languages.
- Replaced pip package with custom.
- Adeded Draggable to iFrame pip.
- Added pip disable option.
- pip updated
- Maintain playback position in pip fixed.
- Removed `native_dio_adapter` to remove Cronet.

### v0.8.0

- Added Invidious service.
- Replaced pip package with custom.
- Optimized code.
- Removed unwanted fetching.
- Router fixed
- Default service changed to iFrame
- All the pip modes are draggable except iFrame.
- Default hls changed to false.
- Settings ui package changed to custom for more optimization.

### v0.7.1

- Added explode service.
- Added iFrame service.
- Added more regions.
- Merged Chinese and Portuguese (Brazil).
- Performance optimized.

### v0.7.0

- Added instances selection.
- Added Russian language.
- Added picture in picture support.
- Added shimmer effect.
- Added view on YouTube button for channels.
- Fixed related videos duration issue.
- Fixed #26 issue.

### v0.6.9

- Added Turkish language.
- Added distraction-free section in settings.
- Added option to hide the title when sharing.
- Fixed related videos title issue.

### v0.6.8

- google_fonts replaced with local fonts.
- Added open in YouTube button.
- Added system theme.

### v0.6.7

- Removed cleartextTraffic.
- Reenabled HLS cache.

### v0.6.6

- Added channel on appear on search result.
- Added Channel view screen.
- Added channel videos auto loading on scroll.
- Added Channel view from Comments.
- Minor bug fixes.
- Reply comment bottomsheet dissmiss button removed.

### v0.6.5

- subtitle added
- files organized
- unlimited comments & comments replies added
- unlimited search result scroll added
- bug on search suggession fixed
- tumbnail image cache added

### v0.6.0

- video player changed, `river player -> better player`.
- video saving bug fixed.
- performance optimization.
- dislike button on light theme fixed.
- subtitle configuration 60% completed.

### v0.5.0

- Initial release.
