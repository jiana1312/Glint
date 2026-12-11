# Glint for macOS

A native menu-bar companion that follows the system pointer across displays. Pressing Fn–Option freezes the pointed location without drawing over it and keeps reading that display for the interaction even if the pointer moves. Glint sends only the newest compressed frame, the selected point, and the submitted question to the local Glint server. It explains the answer conversationally beside the cursor. Spoken answers require explicit opt-in.

## Build and run

```bash
npm run build
npm start
./macos/setup-signing-identity.sh   # once, for stable permissions
npm run mac:build
open build/Glint.app
```

### Why the signing identity matters

macOS ties Input Monitoring, Microphone, Speech Recognition, and Screen Recording
grants to the app's signature. An ad-hoc signature is identified by its cdhash,
which changes on every build, so macOS silently treats each rebuild as a new app
and drops the grant. `setup-signing-identity.sh` creates a local self-signed
certificate (`ScreenSage Local Signing`) so the designated requirement stays
`identifier "com.screensage.companion" and certificate leaf = H"..."` across
builds, and one grant keeps working. It is a development identity only; shipping
still needs an Apple Developer certificate, hardened runtime, and notarization.

If a grant ever looks stuck, clear it and let the app re-prompt:

```bash
tccutil reset ListenEvent com.screensage.companion
```

On first launch, allow Glint in **System Settings → Privacy & Security → Input Monitoring**. That is the permission macOS requires for the global Fn–Option shortcut; Accessibility is not required. The menu keeps all four permission states current and attaches the shortcut as soon as Input Monitoring is granted.

## First run

The panel opens on a first-run walkthrough, headed by Glint's mark: a thin periwinkle globe with a faint graticule and a solid glyph. It says up front that nothing runs in the background and that a screenshot is taken only while the shortcut is held, then asks for the four permissions. Once they are all granted it takes an email check-in stored on this Mac only, and a **Start** button hands over to a short on-screen welcome: the greeting types itself onto the cursor, Glint finds one concrete thing on your screen and points at it with a short comment, then invites you to tap or hold Fn–Option and introduce yourself. **Watch onboarding again** in the panel footer replays the welcome. The completion flag and the email live in `UserDefaults` and are never uploaded.

Point at the subject and tap Fn–Option from any app to open the compact cursor-adjacent text composer, or keep holding it to dictate. Capture stays anchored to the selected display without showing a focus circle. The cursor companion becomes a microphone-responsive waveform while listening; release the keys to submit. While Glint works, the cursor becomes a calm progress indicator, then a conversational explanation appears in a readable card that automatically opens away from nearby screen edges. When one visible location helps, Glint separately draws a path to the model-selected target and labels it there. When the model answers with a drawn mark instead, the companion strokes that mark on over what it is explaining, one stroke at a time, holding for a few seconds before returning to the cursor. Glint answers how-to questions as numbered steps, one action per line, and answers everything else in one or two direct sentences, going deeper when asked.

The app menu's **Speak responses** toggle is off by default and persists your choice. This is application-level consent rather than a macOS privacy grant because ordinary speech synthesis has no TCC permission prompt. Visual guidance remains complete when spoken output is off.

## Which model answers

The native app bundles the MLX runtime and manages Qwen3-VL 4B itself. During setup, Glint downloads the model into `~/Library/Application Support/Glint/Models`, loads it, and reports progress in the menu. Students do not install Ollama, configure a server, create a model account, or provide an API key. Screen questions remain on the Mac.

The TypeScript service and its optional Ollama or Anthropic configuration belong to Glint Notes and browser development only; they are not part of native app setup.
