# Glint

Glint is a local-first macOS screen companion. Point at something and tap **Fn–Option** to type a question, or hold the keys to dictate. A circular reticle marks that exact point — or drag with the pointer to draw a circle around the exact area yourself, the way you would with a marker. While a question is open Glint takes the pointer on that display so the drawing never reaches the app underneath, and sends only the newest frame plus a high-resolution close-up of the circled area with the submitted question. Like a temporary marker annotation, the hand-drawn circle fades away on its own a moment after you finish drawing it — but Glint remembers exactly what you circled. The answer is explained conversationally beside the cursor. Spoken answers are optional and disabled until you explicitly enable them.

> The current executable, app bundle, and some source types still use the working name `ScreenSage`. The repository and product name are Glint.

## What it does

- Runs as a native menu-bar app on macOS.
- Opens a compact composer next to the pointer from any application.
- Supports typed questions and hold-to-talk dictation.
- Sends one compressed frame per submitted question, plus a high-resolution close-up of anything you circle.
- Uses a local Ollama vision model by default, with Anthropic as an optional hosted provider.
- Gives a direct one- or two-sentence explanation by default and goes deeper when asked.
- Shows the complete conversational answer beside the cursor.
- Speaks answers only after you enable **Speak responses** in the app menu.
- Tracks Input Monitoring, Microphone, Speech Recognition, and Screen Recording permissions in the menu.

## Architecture

```text
Fn–Option
      │
      ▼
Native Swift app ── JPEG + question + focus ──▶ Local TypeScript server
      ▲                                      │
      │                                      ├── Ollama vision model
      └──────── explanation ◀───────────────└── Anthropic Claude
```

The native app owns the shortcut, capture, overlays, dictation, speech, pointer drawing, and on-screen pointer guidance. The server owns provider credentials, model requests, explanation style, response validation, and health reporting. When one visible location helps, Glint draws a path to it and circles the target with a loop sized to the element. See [DESIGN.md](DESIGN.md) for the full design.

## Requirements

- macOS 14 or later
- Xcode toolchain with Swift 6.2 support
- Node.js and npm
- One vision provider:
  - [Ollama](https://ollama.com/) with an image-capable model, or
  - an Anthropic API key or authenticated `ant` profile

Text-only models do not work because every question includes a screenshot.

## Quick start

### 1. Install dependencies

```bash
npm ci
cp .env.example .env
```

### 2. Configure a model

For the local path, install and select an Ollama vision model:

```bash
ollama pull qwen2.5vl:7b
```

```dotenv
AI_PROVIDER=ollama
OLLAMA_URL=http://127.0.0.1:11434
OLLAMA_MODEL=qwen2.5vl:7b
PORT=3000
```

To use Anthropic instead:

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
open build/ScreenSage.app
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
