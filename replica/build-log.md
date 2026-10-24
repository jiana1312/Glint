# ScreenSage build log

Date: 2026-10-24

| ID | status | verification | missing checks | notable difficulty |
| --- | --- | --- | --- | --- |
| S01 | done | Desktop welcome screenshot at 1440×1000; route returned HTTP 200 | Automated keyboard and console-error pass | Keeping the privacy boundary clear without borrowing source-product copy or visuals |
| S02 | partial | Desktop screenshot at 1440×1000, mobile screenshot at 390×844, route and invalid API request verified | Interactive screen-picker and microphone permissions, external share ending, browser console, and a paid Claude response | Mapping a normalized point over an object-contained screen preview and waiting safely for video metadata |
| S03 | partial | Desktop preferences screenshot at 1440×1000; route returned HTTP 200 | Interactive toggles, blocked-storage state, clear-during-response, mobile and keyboard-only passes | Keeping settings and bounded conversation state local without adding a server database |
| N01 | partial | Native Swift package compiled, 2/2 coordinate tests passed, ad-hoc signed app bundle launched | Screen Recording approval, live API answer, multi-display hardware pass, release signing and notarization | Keeping the overlay click-through while mapping top-left model coordinates into AppKit's global coordinate space |
| N02 | partial | Minimal 16-point cursor built; Control–Option transition test passed; 3/3 native tests passed; bundle rebuilt and signature verified | Accessibility, microphone, speech recognition, and multi-display hardware approval; live voice flow; release signing and notarization | Modifier-only push-to-talk needs an event tap plus asynchronous speech finalization without intercepting keystrokes |
| N03 | partial | Matched the MIT reference cursor geometry, #3380FF color, glow, offset, tracking interval, spring, reactive five-bar waveform, and spinner; 3/3 tests passed; rebuilt app launched | Visual comparison against live Clicky, permission flow, and physical multi-display test | Matching the reference required reproducing its equilateral path and audio-power smoothing instead of using SF Symbols |
| N04 | partial | Added a bottom-center dictation HUD with live transcript, reactive waveform, processing state, and actionable Accessibility recovery; 3/3 tests passed; release bundle rebuilt and signature verified | Relaunch was blocked by the execution policy, so the HUD still needs an in-app visual pass plus live microphone and permission testing | The reference repository only uses cursor-state visuals, so the larger dictation HUD is an independent Wispr-style treatment |

## Verification summary

- `npm run check`: TypeScript build passed; 5/5 web unit tests passed.
- `npm run mac:test`: native Swift build passed; 3/3 coordinate and shortcut-transition tests passed.
- `npm run mac:build`: ad-hoc signed `build/ScreenSage.app` produced; strict signature verification passed after the dictation HUD changes.
- `/health`: HTTP 200 with `{"ok":true}`.
- `/`, `/app`, `/settings`, `/design`, `/app.js`, and `/styles.css`: HTTP 200.
- `POST /api/ask` with invalid input: HTTP 400 with a safe validation message.
- No paid Anthropic request was made.
- Google Chrome headless emitted macOS display/allocator warnings while still writing all requested screenshots.
- The project is tracked in a local Git repository; no private GitHub remote has been created yet.
