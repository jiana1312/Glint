# ScreenSage for macOS

A native menu-bar companion that follows the system pointer across displays. It captures the display under the pointer only after a question is submitted, sends one compressed frame to the local ScreenSage server, and teaches visually with a complete answer plus an optional path and highlighted model-provided point. Spoken answers require explicit opt-in.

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

On first launch, allow ScreenSage in **System Settings → Privacy & Security → Input Monitoring**. That is the permission macOS requires for the global Control–Option shortcut; Accessibility is not required. The menu keeps all four permission states current and attaches the shortcut as soon as Input Monitoring is granted.

Tap Control–Option from any app to open the compact cursor-adjacent text composer, or keep holding it to dictate. The cursor companion becomes a microphone-responsive waveform while listening; release the keys to submit. While Glint works, the cursor becomes a calm progress indicator, then the complete answer appears in a readable card that automatically opens away from nearby screen edges. When the model identifies a useful point, the companion draws a path and target ring, follows the quadratic Bézier flight, shows the target label and complete teaching answer, then returns.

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

A local 9.7B vision model answers in roughly 9–12 seconds per question (the server disables the model's reasoning mode, keeps it resident with `keep_alive`, caps the answer at 320 tokens, and warms it at boot); Claude answers in a few seconds. Latency scales almost entirely with decode speed — on Low Power Mode or a nearly dead battery the same question can take several times longer. Text-only models cannot be used: the server sends a screenshot with every question.
