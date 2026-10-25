# Glint Design

**Status:** Implemented prototype  
**Last updated:** 2026-10-25

## Purpose

Glint helps a person ask a short question about the interface currently under their pointer without leaving the active application. It combines a native, cursor-adjacent interaction with a vision model and returns visual teaching guidance, including a drawn path and highlighted target when useful. Spoken output is an optional, explicit opt-in.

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
    U[Control–Option] --> A[Native macOS app]
    A -->|question + JPEG data URL| S[Local TypeScript server]
    S -->|local request| O[Ollama vision model]
    S -->|hosted request| C[Anthropic Claude]
    O --> S
    C --> S
    S -->|answer + optional point| A
    A --> V[Teaching overlay, target drawing, optional speech]
```

Glint has two runtime processes:

1. The native Swift app handles macOS integration and presentation.
2. The TypeScript server handles model selection, model credentials, request formatting, response validation, and health reporting.

The current repository also contains a browser prototype and an optional Cloudflare Worker. They share the product direction but are not required by the native app's `/api/ask` path.

## Native application

The native target is a Swift 6.2 executable for macOS 14 and later.

| Component | Responsibility |
| --- | --- |
| `ScreenSageApp.swift` | Application state, permission lifecycle, hotkey lifecycle, request orchestration, and menu UI |
| `GlobalHotKey.swift` | Listen-only Control–Option event tap with global/local monitor fallback |
| `PromptPanelController.swift` | Cursor-adjacent typed and dictated prompt UI |
| `SpeechTranscriber.swift` | Microphone capture and Speech framework transcription |
| `ScreenCaptureService.swift` | Captures the display under the pointer with ScreenCaptureKit |
| `APIClient.swift` | Sends one question and JPEG to the local `/api/ask` endpoint |
| `OverlayController.swift` | Status, answer, and pointer-guidance overlays |
| `Models.swift` | Guidance data and coordinate mapping |
| `DesignSystem.swift` | Shared native visual constants and cursor behavior |

### Interaction model

Control–Option is treated as a chord with two paths:

- **Tap:** open the text composer next to the pointer.
- **Hold:** begin dictation; releasing the chord submits the recognized text.

A submitted question follows this sequence:

1. Record the current pointer and display context.
2. Capture one frame from the display under the pointer.
3. Compress the frame as JPEG.
4. Send the question and image to the local server.
5. Decode an answer and optional image-space point.
6. Show the complete answer on screen.
7. If a point exists, map it back to the display, draw a path and target ring, guide the pointer to it, and keep the teaching answer visible before returning.
8. Speak the answer only when the person has explicitly enabled **Speak responses**.

The app does not capture continuously. Capture starts only after a question is submitted.

### State and failure behavior

The user-visible flow is effectively:

```text
idle → composing or listening → processing → answering or guiding → idle
                                  └──────────── error ────────────┘
```

Each boundary can fail independently. Permission failures stay actionable in the menu. Capture and network failures return the app to idle and show a user-readable message. A missing target point is valid; the app can answer without moving the pointer.

## Server

`src/server.ts` is a small Node HTTP server. The native client targets `http://127.0.0.1:3000` by default.

### Native routes

| Route | Purpose |
| --- | --- |
| `POST /api/ask` | Accept a question and screenshot, call the configured vision provider, and return guidance |
| `GET /health` | Report the selected provider, model, and actual model readiness |

The server also supports browser-prototype routes for chat, text-to-speech, and transcription setup. Those routes are separate from the native request path.

### Provider selection

The server loads `.env` at startup.

- `AI_PROVIDER=ollama` sends the screenshot to an image-capable model at `OLLAMA_URL`.
- `AI_PROVIDER=anthropic` uses the official Anthropic SDK and `ANTHROPIC_API_KEY` or an authenticated `ant` profile.
- If `AI_PROVIDER` is omitted, the server selects Anthropic when a key is present and Ollama otherwise.

The provider must produce a concise answer and may produce a target point. Provider-specific output is normalized into the same native response shape. The Ollama path disables reasoning mode, caps generation, keeps the model resident, and warms it at server startup to reduce first-request latency.

### Readiness and timeouts

`GET /health` checks that the configured Ollama model is installed instead of reporting process health alone. Anthropic readiness reflects provider configuration rather than making a paid test request.

Local vision inference may be slow on battery or Low Power Mode. The server allows up to 180 seconds for model work, while the native client allows 190 seconds so the server can return a useful error before the client times out.

## Data contracts

The native request is JSON:

```json
{
  "question": "Where do I change this setting?",
  "image": "data:image/jpeg;base64,..."
}
```

The successful response is guidance with:

- a required human-readable answer;
- an optional point corresponding to the submitted image.

The server rejects malformed input and normalizes provider output before the native app consumes it. Coordinate conversion remains native because the app owns display geometry, scale, and the original capture context.

## Permission design

Glint requests four macOS privacy grants and keeps their state synchronized while running.

| Permission | Platform check | Why it is needed |
| --- | --- | --- |
| Input Monitoring | CoreGraphics listen-event APIs | Receive Control–Option while other apps are active |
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
- The screenshot is captured only after submission and is sent with that one question.
- With Ollama, model inference stays on the configured Ollama host; the default host is loopback.
- With Anthropic, the question and screenshot leave the machine and are processed by Anthropic.
- Dictation uses Apple's Speech framework and follows the operating system's speech-service behavior.
- The local signing certificate is not a distribution credential and should not be reused as one.
- Inputs from the app and provider remain trust boundaries; the server validates both before returning guidance.

## Testing strategy

The repository keeps tests at the deterministic boundaries:

- Node tests cover shared geometry, message trimming, and state normalization.
- Swift tests cover capture-to-display coordinate mapping, chord transitions, clamping, and pointer-path timing.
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
3. **One request uses one explicit capture.** Do not introduce continuous capture as an optimization.
4. **Guidance may omit a point.** Answers must remain useful without pointer movement.
5. **Permissions follow actual APIs.** Do not request Accessibility as a substitute for Input Monitoring.
6. **Stable signing is part of local correctness.** Permission behavior tested only with changing ad-hoc signatures is not reliable.
