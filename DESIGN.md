# Glint Design

**Status:** Implemented prototype  
**Last updated:** 2026-10-26

## Purpose

Glint helps a person ask a short question about the interface currently under their pointer without leaving the active application. It combines a native, cursor-adjacent interaction with a vision model and returns a conversational explanation beside the cursor. The subject is the location under the pointer at the moment the chord is pressed. When one visible location helps, Glint draws a path to that target and labels it there, and where a mark explains it faster than words it strokes that mark onto the screen. On first launch a short walkthrough introduces the companion, explains the permission model, and remembers that setup locally. Spoken output is an optional, explicit opt-in.

The design favors a small local process, explicit capture, and macOS platform APIs over broad automation.

## Goals

- Make asking about visible UI fast enough to use from any application.
- Keep the interaction close to the pointer rather than opening a separate workspace.
- Support both typing and push-to-talk dictation.
- Work with a local vision model without requiring an account.
- Keep hosted-model credentials outside the macOS app.
- Request only the macOS permissions required by implemented features.
- Preserve privacy grants across local rebuilds through stable development signing.

## Non-goals

- Continuous screen recording or background screenshot collection.
- Accessibility-based control of other applications.
- General-purpose UI automation or autonomous clicking.
- Running a model inside the macOS process.
- Shipping, notarization, or App Store distribution in the current build scripts.
- Supporting text-only language models.

## System overview

```mermaid
flowchart LR
    U[Fn–Option] --> A[Native macOS app]
    A -->|question + JPEG + normalized focus| S[Local TypeScript server]
    S -->|local request| O[Ollama vision model]
    S -->|hosted request| C[Anthropic Claude]
    O --> S
    C --> S
    S -->|conversational explanation| A
    A --> V[Cursor-adjacent answer, optional speech]
```

Glint has two runtime processes:

1. The native Swift app handles macOS integration and presentation.
2. The TypeScript server handles model selection, model credentials, request formatting, response validation, and health reporting.

The current repository also contains a browser prototype and an optional Cloudflare Worker. They share the product direction but are not required by the native app's `/api/ask` path.

## Native application

The native target is a Swift 6.2 executable for macOS 14 and later.

| Component | Responsibility |
| --- | --- |
| `GlintApp.swift` | Application state, permission lifecycle, hotkey lifecycle, request orchestration, and menu UI |
| `GlobalHotKey.swift` | Listen-only Fn–Option event tap with global/local monitor fallback |
| `PromptPanelController.swift` | Cursor-adjacent typed and dictated prompt UI |
| `SpeechTranscriber.swift` | Microphone capture and Speech framework transcription |
| `ScreenCaptureService.swift` | Captures the selected display with ScreenCaptureKit |
| `APIClient.swift` | Sends one question, JPEG, and normalized focus to the local `/api/ask` endpoint |
| `OverlayController.swift` | Status, answer, pointer-guidance, and drawn-mark overlays |
| `Models.swift` | Guidance data, drawn strokes, and coordinate mapping |
| `DesignSystem.swift` | Shared native visual constants, the Glint mark, and cursor behavior |

### Interaction model

Fn–Option is treated as a chord with two paths:

- **Tap:** open the text composer next to the pointer.
- **Hold:** begin dictation; releasing the chord submits the recognized text.

An Fn–Option interaction follows this sequence:

1. Freeze the pointer location without drawing a focus marker and begin refreshing a local frame from that display. The overlay stays click-through on every display, so the pointer keeps behaving normally in the app underneath while a question is open.
2. Let the person type or dictate a question while screen reading remains active and anchored to the selected display.
3. Stop screen reading on submission or cancellation.
4. Send the question, the newest compressed JPEG frame, and the normalized selected point to the local server.
5. Decode the explanation, the optional normalized target point, and any pen strokes the model drew to explain itself.
6. Show the complete answer beside the cursor, drawing a path to the model-selected target and labelling it when one is returned, then stroking on each drawn mark once the companion lands there.
7. Speak the answer only when the person has explicitly enabled **Speak responses**.

The app reads the selected display only while an Fn–Option interaction is active, refreshing the local frame until the question is submitted or canceled. Moving the pointer does not change that selection. Only the newest frame is sent with the question and focus point.

### First-run walkthrough

The panel is a small state machine driven by three inputs — `hasCompletedOnboarding`, `hasSubmittedEmail`, and the four permission grants — resolved by one pure function, `onboardingStep`. The introduction opens under Glint's mark: a thin periwinkle globe, a faint graticule, and one solid ink glyph, drawn flat and two-tone. It is the panel's only decorative element; everything below it stays text and controls. It shows the introduction and privacy explanation first, then the permission rows, then an email check-in, then **Start**. The email and the completion flag are written to `UserDefaults`; the app has no account and uploads neither.

The panel keeps first run to one decision: the mark, three short lines, the permission rows, and a single button, with the settings rows held back until onboarding is done. **Start** closes the panel and runs the welcome on the overlay: a greeting typed onto the cursor a character at a time, a live demo where the native app asks the server for one concrete thing on screen (a request tagged `mode: "onboarding"`, which selects a dedicated pointing prompt), then an invitation streamed a character at a time onto the cursor. Reaching for the shortcut cancels the walkthrough immediately. The demo is best-effort: when the model is unavailable or returns no point, onboarding continues without it. **Watch onboarding again** in the footer replays the same sequence without touching the completion flag.

### State and failure behavior

The user-visible flow is effectively:

```text
idle → composing or listening → processing → answering → idle
                                  └────────── error ──────────┘
```

Each boundary can fail independently. Permission failures stay actionable in the menu. Capture and network failures return the app to idle and show a user-readable message. Pointer guidance animates Glint’s overlay toward the target without moving the system pointer, and a mark the model drew is rendered only inside that same click-through overlay.

## Server

`src/server.ts` is a small Node HTTP server. The native client targets `http://127.0.0.1:3000` by default.

### Native routes

| Route | Purpose |
| --- | --- |
| `POST /api/ask` | Accept a question, screenshot, and focus point; call the configured vision provider; and return guidance |
| `GET /health` | Report the selected provider, model, and actual model readiness |

The server also supports browser-prototype routes for chat, text-to-speech, and transcription setup. Those routes are separate from the native request path.

### Provider selection

The server loads `.env` at startup.

- `AI_PROVIDER=ollama` sends the screenshot to an image-capable model at `OLLAMA_URL`.
- `AI_PROVIDER=anthropic` uses the official Anthropic SDK and `ANTHROPIC_API_KEY` or an authenticated `ant` profile.
- If `AI_PROVIDER` is omitted, the server selects Anthropic when a key is present and Ollama otherwise.

The provider produces a conversational answer. When the person is trying to do something it comes back as numbered steps — one action per line, in the order they would actually perform it — and otherwise as one or two direct sentences, with a thorough explanation when depth is asked for. Numbered steps are the only structure allowed: no markdown, headings, bullets, or emojis. It references visible details when relevant, avoids dead-end follow-up questions, and stays readable both on screen and spoken aloud. Provider-specific output is normalized into the same native response shape. The Ollama path disables reasoning mode, caps generation, keeps the model resident, and warms it at server startup to reduce first-request latency.

### Readiness and timeouts

`GET /health` checks that the configured Ollama model is installed instead of reporting process health alone. Anthropic readiness reflects provider configuration rather than making a paid test request.

Local vision inference may be slow on battery or Low Power Mode. The server allows up to 180 seconds for model work, while the native client allows 190 seconds so the server can return a useful error before the client times out.

## Data contracts

The native request is JSON:

```json
{
  "question": "Where do I change this setting?",
  "image": "data:image/jpeg;base64,...",
  "focus": {
    "x": 0.42,
    "y": 0.68
  },
  "mode": "onboarding"
}
```

Focus uses normalized image coordinates with `(0, 0)` at the top-left and `(1, 1)` at the bottom-right. It identifies the location selected by the person; it is distinct from the optional point a provider can return for response guidance. Drawn strokes use the same normalized coordinates, one ordered list of points per stroke.

`mode` is optional and set only by the first-run walkthrough. It selects a dedicated pointing prompt instead of the answering prompt, so the demo returns one concrete thing to point at.

The successful response contains a required human-readable answer, an optional normalized point, and a list of pen strokes that is empty when nothing is drawn. Providers return a point only when one visible location genuinely helps; the native app maps it into display coordinates and draws the guidance overlay there. There is no radius or bounding box for that point, because the flight and the label mark it rather than a ring. A mark the model wants shown as a shape it traces itself: one to three strokes, two to twenty-four points each, which the app strokes onto the overlay as the companion explains what it drew.

The server rejects malformed input and normalizes provider output before the native app consumes it.

## Permission design

Glint requests four macOS privacy grants and keeps their state synchronized while running.

| Permission | Platform check | Why it is needed |
| --- | --- | --- |
| Input Monitoring | CoreGraphics listen-event APIs | Receive Fn–Option while other apps are active |
| Microphone | AVFoundation | Record dictated questions |
| Speech Recognition | Speech framework | Transcribe dictation |
| Screen Recording | CoreGraphics and ScreenCaptureKit | Capture the selected display |

Accessibility is intentionally not requested. The global shortcut is a listen-only event tap; Glint does not inspect or manipulate another app's accessibility hierarchy.

Speech synthesis output has no macOS TCC grant. Instead, Glint uses a persisted in-app consent setting: **Speak responses** is off by default, disabling it immediately stops current speech, and visual guidance remains complete regardless of that setting.

The app polls permission state because a menu-bar/accessory app may not receive a dependable activation callback when System Settings closes. It registers the global hotkey only while Input Monitoring is granted and unregisters it if the grant is revoked.

## Signing and TCC identity

macOS associates privacy grants with the app's signature. An ad-hoc signature has a changing code-directory hash after rebuilds, which makes the operating system treat each build as a new app.

`macos/setup-signing-identity.sh` creates a local self-signed identity named `ScreenSage Local Signing`. `macos/build-app.sh` uses it when available and falls back to ad-hoc signing with a warning. The identity is deliberately limited to development. Production distribution requires an Apple Developer identity, hardened runtime configuration, and notarization.

## Privacy and security

- The native app sends credentials nowhere and stores no provider key.
- `.env` is ignored by Git and is read only by the local server.
- Screen frames are captured only during an active Fn–Option interaction; only the newest frame is sent with the submitted question.
- The overlay is click-through on every display and never becomes key, so a question never intercepts clicks or keystrokes meant for the app underneath.
- Onboarding state and the first-run email are written to `UserDefaults` on this Mac and are never uploaded.
- With Ollama, model inference stays on the configured Ollama host; the default host is loopback.
- With Anthropic, the question and screenshot leave the machine and are processed by Anthropic.
- Dictation uses Apple's Speech framework and follows the operating system's speech-service behavior.
- The local signing certificate is not a distribution credential and should not be reused as one.
- Inputs from the app and provider remain trust boundaries; the server validates both before returning guidance.

## Testing strategy

The repository keeps tests at the deterministic boundaries:

- Node tests cover shared geometry, message trimming, and state normalization.
- Swift tests cover capture-to-display coordinate mapping, drawn-stroke mapping and anchors, the first-run panel chain, chord transitions, clamping, overlay placement, and pointer-path timing.
- TypeScript compilation checks the server and provider contracts.
- `npm run mac:build` verifies release compilation, app-bundle assembly, and signing.

Run the complete local checks with:

```bash
npm run check
npm run mac:test
npm run mac:build
```

Privacy prompts, global event delivery, ScreenCaptureKit behavior, multi-display geometry, microphone input, and pointer animation require manual testing on macOS.

## Design boundaries

Changes should preserve these boundaries unless the design is intentionally revised:

1. **Native code owns platform behavior.** Shortcut handling, permissions, capture, geometry, overlays, and speech stay in Swift.
2. **The server owns providers.** Model credentials, SDKs, prompts, readiness, and provider normalization stay in TypeScript.
3. **Screen reading is session-scoped.** Capture may refresh during an active Fn–Option interaction, but only one frame leaves the app with the submitted question.
4. **Guidance stays non-invasive.** The overlay is click-through, and it never moves the system pointer or controls another application.
5. **Permissions follow actual APIs.** Do not request Accessibility as a substitute for Input Monitoring.
6. **Stable signing is part of local correctness.** Permission behavior tested only with changing ad-hoc signatures is not reliable.
