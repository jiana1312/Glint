# Glint

Glint is a local-first macOS screen companion. Point at something and tap **Fn–Option** to type a question, or hold the keys to dictate. Glint remembers that location without placing a mark over your screen, and only the newest frame is sent with the submitted question. The first time you open it, Glint introduces itself, walks through the four permissions it needs, and remembers that setup on your Mac. The answer is explained conversationally beside the cursor. When one visible location helps, Glint draws a path to it and labels it there, and when a mark explains it faster than words it travels to the spot and strokes that mark onto the screen, looping the control it means or running an arrow between two things. Spoken answers are optional and disabled until you explicitly enable them.

## What it does

- Runs as a native menu-bar app on macOS.
- Opens a compact composer next to the pointer from any application.
- Supports typed questions and hold-to-talk dictation.
- Captures one compressed frame when summoned and nothing while idle.
- Introduces itself on first launch and keeps that setup on your Mac.
- Downloads and runs Qwen3-VL 4B inside Glint through MLX; Ollama is not required.
- Loads Qwen during app setup so the first lesson does not pay the model cold start.
- Explains how-to questions as numbered steps, one action per line, and answers everything else in a sentence or two before going deeper when asked.
- Shows the complete conversational answer beside the cursor.
- Speaks answers only after you enable **Speak responses** in the app menu.
- Tracks Input Monitoring, Microphone, Speech Recognition, and Screen Recording permissions in the menu.

## Glint Notes

Hold **Fn** and double-tap **Option** to launch Glint Notes. You can also open `http://127.0.0.1:3000/notes` while the local server is running. Glint Notes stores documents, drawings, generated diagrams, recordings, transcripts, tutoring sessions, and quizzes under the local `glint/` folder.

The study flow is deliberately sequential: record or import a class, transcribe it, create structured notes, learn those notes with Tutor mode, and then generate a quiz. Session quizzes are restricted to concepts the tutor actually marked as taught.

### Plans

Glint Notes includes a Free plan and a **Pro plan for ₹2,000/month**. Pro includes 2,000 screen questions, 100 class recordings, 2,000 tutor messages, and 100 generated quizzes each month. Set `GLINT_PRO_CHECKOUT_URL` to the verified hosted checkout URL and activate `GLINT_PLAN=pro` only after the account or payment system grants the Pro entitlement.

## Architecture

```text
Fn–Option
      │
      ▼
Native Swift app ── screenshot + question ──▶ bundled MLX runtime ──▶ Qwen3-VL 4B
      │
      ├── click-through drawing overlays
      └── optional local Notes web service / hosted proxy
```

The native app owns the shortcut, one-shot capture, on-device model request, hint ladder, overlays, dictation, speech, first-run setup, and on-screen guidance. Glint downloads Qwen into its own Application Support directory and runs it through the bundled MLX runtime. The TypeScript server supports Glint Notes and the browser prototype; it is not required for native questions. See [DESIGN.md](DESIGN.md) for the full design.

## Requirements

- macOS 14 or later
- Apple silicon for the bundled on-device model
- Xcode with Swift 6.2 only when building from source
- Node.js and npm only for the optional Notes web service

Text-only models do not work because every question includes a screenshot.

## Quick start

### 1. Install dependencies

```bash
npm ci
cp .env.example .env
```

### 2. Optional Notes provider

The native app needs no model configuration. Glint downloads its managed Qwen model during setup. Only configure a provider if you run the separate Notes web service; for example:

```dotenv
AI_PROVIDER=anthropic
ANTHROPIC_API_KEY=your_key_here
ANTHROPIC_MODEL=claude-opus-5-5
PORT=3000
```

Do not commit `.env`; it is ignored by Git.

### 3. Start the local server

```bash
npm run dev
```

The server listens on `http://127.0.0.1:3000` by default. Check model readiness at `GET /health`.

### 4. Build and launch the app

Create the stable local signing identity once, then build:

```bash
./macos/setup-signing-identity.sh
npm run mac:build
open build/Glint.app
```

The signing identity is for local development only. It keeps macOS privacy grants stable across rebuilds; it does not replace Apple Developer signing or notarization for distribution.

## macOS permissions

Glint needs four privacy grants:

| Permission | Used for |
| --- | --- |
| Input Monitoring | Receiving Fn–Option while another app is active |
| Microphone | Recording dictated questions |
| Speech Recognition | Converting dictation to text |
| Screen Recording | Capturing the display selected when Fn–Option is pressed |

Grant them from the app menu or in **System Settings → Privacy & Security**. Accessibility permission is not required.

Spoken output is separate from macOS privacy grants: speech synthesis has no TCC permission prompt. Glint therefore keeps **Speak responses** off by default and stores your explicit choice when you enable the toggle in its menu. The complete answer always remains available visually.

If Input Monitoring becomes stuck during development, reset it with:

```bash
tccutil reset ListenEvent com.screensage.companion
```

Then relaunch the app and grant it again.

## Commands

| Command | Purpose |
| --- | --- |
| `npm run dev` | Run the TypeScript server with file watching |
| `npm run build` | Compile the TypeScript server |
| `npm start` | Run the compiled server |
| `npm test` | Run Node tests |
| `npm run check` | Compile TypeScript and run Node tests |
| `npm run mac:test` | Run Swift tests |
| `npm run mac:build` | Build and sign the macOS app bundle |

## Repository layout

```text
macos/       Native Swift menu-bar app, tests, resources, and build scripts
src/         Local TypeScript model server
public/      Browser prototype and shared interaction logic
tests/       Node tests for browser/shared core behavior
worker/      Optional Cloudflare Worker implementation
replica/     Product reconstruction and design reference material
```

## Project documents

- [Design](DESIGN.md) — product boundaries, architecture, data flow, and privacy model
- [Contributing](CONTRIBUTING.md) — setup, development rules, tests, and pull-request checklist
- [macOS notes](macos/README.md) — native app behavior, signing, and model details
- [Third-party notices](THIRD_PARTY_NOTICES.md)
