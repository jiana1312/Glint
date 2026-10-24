# Architecture: ScreenSage MVP

## Stack

- **Web app:** Browser application in semantic HTML, tokenized CSS, and modern JavaScript for onboarding, settings, and the browser-compatible assistant flow.
- **macOS app:** SwiftUI + AppKit menu-bar companion with one click-through overlay per display, ScreenCaptureKit capture, Control–Option push-to-talk through a listen-only event tap, Apple speech recognition, and system speech synthesis.
- **Server:** Node.js + TypeScript using the built-in HTTP server — both clients share one validated JSON route, so a web framework is unnecessary.
- **AI:** Official `@anthropic-ai/sdk`, Claude Opus 5.5 vision, low effort, server-side refusal fallback — API credentials never enter the browser.
- **Validation:** Zod shared on the server for request and structured response validation.
- **Storage:** Browser localStorage for conversation and preferences; no server persistence in the MVP.
- **Hosting:** Any Node host with HTTPS. HTTPS is required for production screen/microphone APIs.
- **Testing:** Node's built-in test runner plus TypeScript compilation; no test framework dependency.

There is one server and two clients (web and macOS), with no database, auth, workers, or microservices. The native app keeps credentials server-side by calling the same local API as the browser.

## Trust boundary and data flow

1. The browser asks the person to choose a screen/window through `getDisplayMedia`; capture cannot start silently.
2. A hidden canvas takes one compressed JPEG frame only when a question is submitted.
3. The browser sends `{ question, image }` to this app's `/api/ask` route.
4. The server validates size and media type, removes the data-URL prefix, and calls Claude through the official SDK.
5. The server returns an original answer and optional normalized point `{ x, y, label }`.
6. The browser renders the answer, optionally speaks it, and draws the point over the preview.
7. The macOS companion polls the system pointer and renders a separate click-through triangle beside it.
8. Holding Control–Option records microphone input for local Apple speech recognition; release submits the transcript and captures only the display then under the pointer.
9. A normalized model point is converted from top-left image coordinates to AppKit global coordinates so the buddy can move to the visible target.
10. Neither client writes image or audio payloads to disk. Browser conversation text and settings remain local until cleared.

## Schema

No SQL schema is required for this local-first MVP. The persisted browser record is versioned:

```ts
type LocalStateV1 = {
  version: 1;
  preferences: {
    speakAnswers: boolean;
    autoCapture: boolean;
    hasSeenWelcome: boolean;
  };
  messages: Array<{
    id: string;
    role: "person" | "assistant";
    text: string;
    createdAt: string;
    point?: { x: number; y: number; label: string };
  }>;
};
```

Constraints: at most 40 messages are retained; image frames and audio are never persisted; invalid or unavailable storage falls back to in-memory defaults.

## API

| method path | what it does | who can call it | input | output | flow |
| --- | --- | --- | --- | --- | --- |
| `POST /api/ask` | Analyze one current frame and answer a question | Same-origin browser client; deployment should add rate limiting before public launch | `{ question: string(1..1000), image: data:image/jpeg;base64... (<= 5 MB) }` | `{ answer: string, point: {x,y,label} | null }` | F01, F02 |
| `GET /health` | Deployment health check | Public | none | `{ ok: true }` | operations |
| `GET /`, `/app`, `/settings` | Serve the SPA shell | Public | none | HTML | all |

There are no incoming webhooks, outgoing webhooks, or scheduled jobs in the MVP.

## Route contract

`POST /api/ask` errors:

- `400`: malformed JSON, unsupported image media type, empty/oversized question, or oversized image.
- `413`: request body exceeds the server cap.
- `401`/`503`: server has no valid Anthropic credential.
- `429`: upstream rate limited; person can retry.
- `502`: AI response unavailable or invalid.

The server sends no stack traces or secrets to the browser.

## Parts that bite

- **Capture permission:** denial and capture-ended events are normal states, not exceptional crashes.
- **Browser support:** `getDisplayMedia` needs a secure context in production; speech recognition is not universal, so typed input is always available.
- **Payload limits:** downscale the shared frame and JPEG-compress before upload; enforce a second server-side limit.
- **Latency/cost:** send one frame per request, use low effort, cap output for short guidance, and stop duplicate submissions.
- **Privacy:** no screenshot logging, analytics payloads, server persistence, or browser storage of frames.
- **Rate limits/abuse:** public deployment needs per-IP/account limits before launch; local development does not.
- **Multi-tenancy/GDPR deletion:** no hosted user data in this slice. Clearing local data is immediate; provider retention follows the account's Anthropic settings.
- **Native permissions:** the macOS companion needs Accessibility for the global modifier event tap, Microphone and Speech Recognition for push-to-talk, and Screen Recording for questions; the overlay remains click-through and does not control other applications.
- **Distribution:** the development bundle is ad-hoc signed; public distribution still requires an Apple Developer identity, hardened runtime, notarization, and release signing.

## Build order

### M1 — vertical slice

Screens: S01, S02. Storage: in-memory defaults. Routes: `POST /api/ask`, `GET /health`, SPA shell.

- Welcome/privacy gate.
- Start/stop browser screen share.
- Ask typed question against current frame.
- Render answer and optional point.

### M2 — must-haves

Screens: S02. Storage: LocalStateV1. Route: unchanged.

- Voice recognition with typed fallback.
- Spoken answers and stop-speech control.
- Permission, capture-ended, validation, auth, rate-limit, and upstream error states.
- Keyboard and mobile behavior.

### M3 — should-haves

Screens: S03. Storage: LocalStateV1 preferences and bounded message history. Routes: SPA `/settings`.

- Speech and auto-capture preferences.
- Clear local conversation.
- Installable manifest if the browser behavior is accepted.

### M4 — native macOS companion

- Menu-bar app and click-through overlay on every display.
- Buddy follows the system pointer and moves to model-provided visual guidance.
- Hold Control–Option to record a question; release transcribes it and submits.
- A menu-bar action opens a typed prompt as a fallback.
- ScreenCaptureKit captures the display under the pointer only after submission.
- Reuses `POST /api/ask`; credentials remain on the local server.

Native conversation history, release signing/notarization, accounts, quotas, billing, OAuth integrations, and durable jobs remain separate milestones.
