# ScreenSage for macOS

A native menu-bar companion that follows the system pointer across displays. Pressing Fn–Option freezes the pointed location, marks it with a circular reticle, and keeps reading that display for the interaction even if the pointer moves. Glint sends only the newest compressed frame, the selected point, and the submitted question to the local ScreenSage server. It explains the answer conversationally beside the cursor. Spoken answers require explicit opt-in.

## Build and run

```bash
npm run build
npm start
./macos/setup-signing-identity.sh   # once, for stable permissions
npm run mac:build
open build/ScreenSage.app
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

On first launch, allow ScreenSage in **System Settings → Privacy & Security → Input Monitoring**. That is the permission macOS requires for the global Fn–Option shortcut; Accessibility is not required. The menu keeps all four permission states current and attaches the shortcut as soon as Input Monitoring is granted.

Point at the subject and tap Fn–Option from any app to open the compact cursor-adjacent text composer, or keep holding it to dictate. A circular reticle marks the selected point while capture stays anchored to that display. While the question is open, dragging the pointer draws a hand-drawn circle around the exact area you mean: Glint takes the pointer on that display so the drawing never reaches the app underneath, while the menu bar, Dock, and other displays keep behaving normally. The circled area is sent to the model as a high-resolution close-up captured at the display's native resolution, so it reads that area in more detail than the rest of the page. The cursor companion becomes a microphone-responsive waveform while listening; release the keys to submit. While Glint works, the cursor becomes a calm progress indicator, then a conversational explanation appears in a readable card that automatically opens away from nearby screen edges. When one visible location helps, Glint separately draws a path to the model-selected target and circles it with a drawn loop sized to that element. Glint answers in one or two direct sentences by default and gives a thorough explanation when asked.

The app menu's **Speak responses** toggle is off by default and persists your choice. This is application-level consent rather than a macOS privacy grant because ordinary speech synthesis has no TCC permission prompt. Visual guidance remains complete when spoken output is off.

## Which model answers

The app expects the local server at `http://127.0.0.1:3000` and never holds a credential itself. The server loads `.env` at startup and picks a provider:

| `AI_PROVIDER` | Requirement | Notes |
| --- | --- | --- |
| `ollama` (default with no key) | Ollama running locally | Free, offline, no account. Needs a **vision** model, e.g. `ollama pull qwen2.5vl:7b`; on this machine `paperlens:latest` works |
| `anthropic` (default with a key) | `ANTHROPIC_API_KEY` | Hosted Claude, faster and stronger; costs money |

```bash
AI_PROVIDER=ollama
OLLAMA_MODEL=paperlens:latest
OLLAMA_URL=http://127.0.0.1:11434
```

A local 9.7B vision model answers in roughly 9–12 seconds per question (the server disables the model's reasoning mode, keeps it resident with `keep_alive`, caps the answer at 640 tokens, and warms it at boot); Claude answers in a few seconds. Latency scales almost entirely with decode speed — on Low Power Mode or a nearly dead battery the same question can take several times longer. Text-only models cannot be used: the server sends a screenshot with every question.
