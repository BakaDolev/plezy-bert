/// Content for the in-app fork changelog screen. Plain English, newest first.
///
/// Fork-local (this file does not exist upstream). Update the `This fork` section
/// whenever a fork build ships (its version comes from the release build).
library;

class ChangelogEntry {
  final String date; // ISO YYYY-MM-DD, or a range label
  final String title;
  final List<String> changes;
  const ChangelogEntry({required this.date, required this.title, required this.changes});
}

class ChangelogSection {
  final String heading;
  final String subtitle;
  final List<ChangelogEntry> entries;
  const ChangelogSection({required this.heading, required this.subtitle, required this.entries});
}

/// The two histories shown in the app: what the fork added, and what the stock
/// Plezy it is built on brought.
const List<ChangelogSection> forkChangelog = [
  ChangelogSection(
    heading: 'This fork',
    subtitle: 'What the voice-control fork adds on top of Plezy',
    entries: [
      ChangelogEntry(
        date: '2026-12-08',
        title: '2.2.0: change the queue while it plays',
        changes: [
          'For voice control: the remote can add titles to the end of what is playing or as the next one up, take one out, move one, and read the list back. What is on keeps playing, with no restart and no jump.',
          'In the player, the Queue panel has a menu on each upcoming item: Play next, Move up, Move down and Remove.',
          'A movie playing on its own gets a queue the first time something is added after it.',
        ],
      ),
      ChangelogEntry(
        date: '2026-12-08',
        title: '2.1.1: play a list by voice, phone PiP and sound fixes',
        changes: [
          'For voice control: the remote can send a list of titles, and Plezy plays them one after another (two episodes, a movie and then an episode, or a whole lineup).',
          'On phones, the picture-in-picture window no longer goes blank after you turn the screen off and on.',
          'On phones, closing the picture-in-picture window while the video is still loading now pauses it too.',
          'On Android, a video stays paused after a call or another app (TikTok, Reels) takes the sound, until you press Play. Music still picks up again by itself.',
          'On Android, a call now pauses Plezy even if you pressed Play after another app had played sound.',
        ],
      ),
      ChangelogEntry(
        date: '2026-11-13',
        title: '2.0.2: damaged files, the PC window, TV menus',
        changes: [
          'A damaged video file no longer freezes the player: the controls keep working through the broken part, and picture and sound line up again by themselves afterwards.',
          'On the PC, the window keeps its size when Plezy opens on a second monitor with a different scale (it got a fifth smaller at every launch).',
          'On TVs, if the Skip Intro or Skip Credits button has faded, OK brings the controls back with Skip selected; Down goes to Pause.',
          'On TVs, the subtitle menu opens with your current subtitle selected and the list shown from the top, instead of on Search Subtitles.',
          'About → Changelog now lists 2.0.0, and version numbers no longer say "(beta)".',
        ],
      ),
      ChangelogEntry(
        date: '2026-11-05',
        title: '2.0.0: the first full release on Plezy 2.25',
        changes: [
          'Everything in 1.0.1 to 1.0.3 below, as a full release for every device.',
          'Versions from now on: the first number for big things or a move onto a new Plezy, the second for a good new feature, the last for bug fixes.',
        ],
      ),
      ChangelogEntry(
        date: '2026-11-05',
        title: '1.0.3 (beta): Shuffle Series, faster start on the PC',
        changes: [
          "Long-press an episode to Shuffle Series: it shuffles that episode's whole show. Shows and seasons call it Shuffle Series now too (it was Shuffle Play).",
          'On the PC, Plezy no longer sits on "Connecting to servers" while it checks for leftover downloads; it waits at most a second.',
          'On Android TVs, Normalize Loudness is a little louder again (about 2 dB more than 1.0.2).',
          "For voice control: the remote can switch Plezy to another profile, checking that profile's PIN with Plex. It also works from the profile picker at startup.",
        ],
      ),
      ChangelogEntry(
        date: '2026-11-05',
        title: '1.0.2 (beta): louder Normalize Loudness on TVs',
        changes: [
          'On Android TVs, Normalize Loudness is about 5 dB louder again: the lighter leveller from Plezy 2.25 started fast but played too quietly through TV speakers. Phones and PCs are unchanged.',
        ],
      ),
      ChangelogEntry(
        date: '2026-11-05',
        title: '1.0.1 (beta): caught up to Plezy 2.25',
        changes: [
          'Rebuilt on the latest Plezy (2.25 and the fixes after it, up two releases from 2.23.0) with every fork feature replayed on top.',
          'An audio output picked by voice is remembered for later videos, like a pick in the player menu.',
          'A phone playing on with the screen off stays in its Watch Together room and keeps following it.',
          'Hide Spoilers also blurs the picture and hides the summary on the episode page.',
          'An actor opened from Search gets the full actor page: bio, Known For and the whole filmography.',
        ],
      ),
      ChangelogEntry(
        date: '2026-10-22',
        title: '0.0.3 (beta): every version in this changelog',
        changes: [
          'This changelog now lists every version of the fork, from 0.0.1 on, and each new version adds its own entry.',
        ],
      ),
      ChangelogEntry(
        date: '2026-10-22',
        title: '0.0.2 (beta): the silent installer stays silent',
        changes: [
          'Double-clicking the silent installer shows only its progress bar; it no longer stops on a "Ready to Install" page.',
          'The first version delivered inside the app: 0.0.1 offered it on Windows and Android, one click each.',
        ],
      ),
      ChangelogEntry(
        date: '2026-10-22',
        title: '0.0.1 (beta): it updates itself, and a real Windows installer',
        changes: [
          'Plezy Fork updates itself: when it opens, or from About > Check for updates, it offers the next build in its own window (Install, Later or Skip), never while something plays. Every update is signature-checked before it installs.',
          'About > Beta updates: take each beta as it comes out, or only full releases.',
          'Windows: an installer that puts Plezy Fork beside the official Plezy (and can remove the official one, keeping your settings), and a silent installer for unattended machines.',
          'The fork has its own version number, shown in About.',
        ],
      ),
      ChangelogEntry(
        date: '2026-10-13',
        title: 'Caught up to Plezy 2.23.0',
        changes: [
          'Rebuilt on the latest Plezy (up two releases from 2.21.0) with every fork feature replayed on top.',
          'Screen-off listening keeps going past the "Up next" countdown, which Plezy now pauses in the background, and through the parts of a movie split across several files.',
          'Unlocking the phone no longer reloads an episode that already finished, or restarts a stream you stopped from the Plex dashboard.',
          'A voice seek stays inside the title, and a voice sync change shows in the sync setting and stays with that episode.',
        ],
      ),
      ChangelogEntry(
        date: '2026-10-13',
        title: 'Intros skip with the screen off, the TV wakes straight back into your show',
        changes: [
          'Screen-off listening skips intros again, and every episode uses its own intro and credits times, not those of the episode you started on.',
          'On the TV, waking from the screensaver goes straight back to your paused show instead of reloading it.',
        ],
      ),
      ChangelogEntry(
        date: '2026-10-10',
        title: 'Screen-off audio through the night, the full actor page on TV',
        changes: [
          'Screen-off listening no longer dies about a minute after an episode that ends without a credits marker: the "Up next" countdown no longer drops the background media service.',
          'Unlocking the phone after the stream lost its connection with the screen off no longer leaves it buffering for minutes: the stream is rebuilt where you left off.',
          'On the TV, opening an actor from a movie or show page shows the full actor page (bio, Known For, filmography), not just your library titles.',
        ],
      ),
      ChangelogEntry(
        date: '2026-09-28',
        title: 'Smoother screen-off audio, a TV actor page that fits',
        changes: [
          'Turning the phone screen off no longer cuts the audio for a few seconds: the switch to the low-data stream now waits for the next episode.',
          'On the TV the actor page fits the screen: a smaller header, compact library cards, and a filmography list whose last rows stay on screen.',
        ],
      ),
      ChangelogEntry(
        date: '2026-09-24',
        title: 'Caught up to Plezy 2.21.0',
        changes: [
          'Rebuilt on the latest Plezy (up five releases from 2.16.0) with every fork feature replayed on top.',
          'A voice command sent right after a title opens (e.g. "play X at volume 30") no longer gets lost while the player is still starting.',
          'Setting the volume by voice now shows the on-screen volume pill, like any other volume change.',
          'The app stops logging a warning every few seconds when no voice controller is connected.',
        ],
      ),
      ChangelogEntry(
        date: '2026-09-15 – 09-21',
        title: 'Actor and episode pages, steadier background audio',
        changes: [
          'A full actor page (bio, known-for, filmography) and a page for each episode, on every device.',
          'On the phone, screen-off audio keeps playing with working lock-screen controls, closing picture-in-picture pauses, and long listening sessions use less data so the audio lasts through network hiccups.',
        ],
      ),
      ChangelogEntry(
        date: '2026-08-20',
        title: 'Caught up to Plezy 2.16.0, and this changelog',
        changes: [
          'Rebuilt on the latest Plezy (up three releases from 2.13.0) with the whole voice-control command set replayed on top.',
          'Added this in-app changelog and a "Voice-control fork" marker on the About screen, so you can tell this build from stock Plezy.',
          'Kept the session log complete while the in-app log viewer follows your debug setting again.',
        ],
      ),
      ChangelogEntry(
        date: '2026-08-14',
        title: 'Make it fullscreen by voice',
        changes: [
          'An absolute "go fullscreen / leave fullscreen" command, so it can\'t flip the wrong way and doesn\'t steal focus.',
          'Fixed desktop shortcuts so they always launch the current build.',
        ],
      ),
      ChangelogEntry(
        date: '2026-08-11',
        title: 'Keep playing on the phone with the screen off',
        changes: [
          'On a phone, video used to die when backgrounded; now the audio keeps playing like a podcast, with lock-screen controls. Phone only.',
        ],
      ),
      ChangelogEntry(
        date: '2026-08-10',
        title: 'Subtitles land on the right language on the TV',
        changes: [
          'Asking for a subtitle language during a source switch now settles on the correct track instead of flickering onto the wrong one.',
        ],
      ),
      ChangelogEntry(
        date: '2026-07-22 – 07-28',
        title: 'The voice command set (why this fork exists)',
        changes: [
          'Play a specific title, jump to a position, shuffle a show, mark watched / unwatched.',
          'Pick a subtitle or audio track by language, set quality, pick the audio output device, nudge A/V sync, set speed, zoom the picture.',
          'Fixed play / pause, skip intro / credits and set volume, which were defined but did nothing in stock Plezy.',
          'The app now reports now-playing, tracks, volume and more, so a controller can confirm a command actually landed.',
        ],
      ),
    ],
  ),
  ChangelogSection(
    heading: 'Plezy (upstream)',
    subtitle: 'The stock app this build is based on — highlights from 2.17 → 2.25',
    entries: [
      ChangelogEntry(
        date: 'Plezy 2.17 – 2.20',
        title: 'Playback',
        changes: [
          'Android now plays through mpv by default: 10-bit/HDR, Dolby Vision on Google TV, audio passthrough.',
          'Playback recovers: a Retry screen on a failed open, failures reported in seconds, and Back reliably leaves the player.',
          'Pick audio and subtitle tracks before pressing Play; smoother display matching on 90/120 Hz screens.',
        ],
      ),
      ChangelogEntry(
        date: 'Plezy 2.17 – 2.20',
        title: 'Everything else',
        changes: [
          'Live TV recording (Jellyfin/Emby) and guide search; watch-together host transfer.',
          'Account preferences stored on the server so they follow you between devices; a reorganised Settings screen.',
          'Windows remembers where a snapped window sits, and starts faster.',
        ],
      ),
      ChangelogEntry(
        date: 'Plezy 2.21',
        title: 'Filters and volume',
        changes: [
          'Library filters with multiple values, exclusions and ranges; grouping, sorting and filters for downloads.',
          'An on-screen pill for every volume change, and a "shuffle starts at the beginning" setting.',
          'Image subtitles no longer draw a box behind them; non-16:9 video is letterboxed on Android.',
          'Ctrl+R / Cmd+R refreshes the current page on desktop.',
        ],
      ),
      ChangelogEntry(
        date: 'Plezy 2.22',
        title: 'Playback and search',
        changes: [
          'Search finds actors and directors.',
          'DTS plays as surround instead of silence on TVs without DTS, and audio no longer drops out on low-RAM TV boxes.',
          '4K HDR plays smoothly on weaker TV boxes, and Windows matches 23.976, 29.97 and 59.94 Hz displays.',
          'Play, pause, seek and skip from the voice remote also control music.',
        ],
      ),
      ChangelogEntry(
        date: 'Plezy 2.23',
        title: 'Multi-part movies and steadier streams',
        changes: [
          'Movies split across several files play as one title, and a stream stopped from the Plex dashboard stays stopped.',
          'Streams no longer stall at start when the network ignores IPv6 lookups, and slow servers are waited on instead of reported unreachable.',
          'Enter skips the intro on desktop; phone detail pages show IMDb, Rotten Tomatoes and TMDB ratings.',
          'Downloads resume where they stopped on Android, group by collection, and can be retried in bulk.',
        ],
      ),
      ChangelogEntry(
        date: 'Plezy 2.24',
        title: 'Person pages and smoother TV boxes',
        changes: [
          'Person pages show a biography, birth and death dates and birthplace; detail pages show scores from connected Trakt, Simkl, MyAnimeList, AniList and MDBList accounts.',
          'Plex playback no longer crashes seconds in on 32-bit Android TV boxes, and TV boxes drop fewer frames in menus and the player.',
          'Normalize Loudness no longer stutters video on Android, and 24 fps video no longer judders on a 60 Hz display.',
          'The audio output picked in the player is remembered across videos, and Skip Credits no longer appears in the middle of a movie.',
          'Watch Together rooms run on Open Watch Party and work across servers.',
        ],
      ),
      ChangelogEntry(
        date: 'Plezy 2.25',
        title: 'Latest release',
        changes: [
          'Skip Intro and Skip Credits recognise chapters with generic or non-English names.',
          'plezy:// links can open a chosen profile and play a movie or show from any server, and wake Google TV from the screensaver.',
          'Passthrough no longer stops playback after a display mode switch, and resuming no longer skips audio on Android.',
          'The TV remote keeps working after switching profiles, and backing out of a finished episode focuses the next one in Continue Watching.',
        ],
      ),
      ChangelogEntry(
        date: 'After 2.25',
        title: 'Fixes since the release',
        changes: [
          'The TV remote\'s OK button keeps working on boxes that report it as a modifier key.',
          'Continue Watching asks which copy to play when it merged several; a whole movie or TV library can be shuffled.',
          'Phones without Vulkan 1.1 no longer crash at launch, and Dolby Vision letterbox bars stay black on Amlogic boxes.',
        ],
      ),
    ],
  ),
];
