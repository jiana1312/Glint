# Contributing to Glint

Glint spans native macOS code, a local TypeScript server, and a browser prototype. Keep changes focused, preserve the boundary between native platform behavior and model-provider code, and test the layer you touch.

## Development setup

1. Install Node.js, npm, and an Xcode toolchain with Swift 6.2 support.
2. Install dependencies and create local configuration:

   ```bash
   npm ci
   cp .env.example .env
   ```

3. Configure either an Ollama vision model or Anthropic credentials in `.env`.
4. Create the stable local signing identity once:

   ```bash
   ./macos/setup-signing-identity.sh
   ```

5. Start the server and build the app:

   ```bash
   npm run dev
   npm run mac:build
   open build/Glint.app
   ```

See [README.md](README.md) for provider setup and [DESIGN.md](DESIGN.md) for system boundaries.

## Working agreements

- Branch from `main` and keep each branch about one change.
- Prefer the smallest complete change over a new abstraction or dependency.
- Match the style, naming, and comment density of the surrounding code.
- Keep provider code and credentials in the TypeScript server, not the native app.
- Keep macOS permissions, capture, display geometry, overlays, and shortcut behavior in Swift.
- Preserve the local Ollama path when changing Anthropic behavior, and preserve the Anthropic path when changing Ollama behavior.
- Do not rename the bundle identifier or signing identity casually; both affect macOS privacy grants.
- Update `README.md` or `DESIGN.md` when setup, permissions, contracts, or architecture change.

## Code style

### TypeScript and JavaScript

- Use the existing TypeScript configuration and ES module style.
- Validate data at HTTP and provider boundaries.
- Return useful client errors without exposing secrets or raw provider responses.
- Keep browser-independent logic in `public/core.mjs` so it remains directly testable.
- Use the official provider SDK when one is already in use; do not add compatibility shims.

### Swift

- Use Swift concurrency for asynchronous work and keep UI state on the main actor.
- Keep platform services small and give `AppModel` ownership of application lifecycle decisions.
- Treat display coordinates explicitly. Capture coordinates, global screen coordinates, and SwiftUI/AppKit coordinates are not interchangeable.
- Pair every installed event tap, monitor, timer, task, or observer with cleanup.
- Keep permission labels aligned with the API that requires them. The global shortcut requires **Input Monitoring**, not Accessibility.

### Shell scripts

- Keep scripts compatible with the existing `zsh` shebang.
- Quote paths and fail on errors.
- Do not weaken code signing or keychain handling to remove a local prompt.
- Temporary key or certificate material must stay in a private temporary directory and be deleted on exit.

## Tests

Run the checks for every layer you change.

### Server or browser code

```bash
npm run check
```

This compiles TypeScript and runs the Node tests.

### Native macOS code

```bash
npm run mac:test
npm run mac:build
```

A successful Swift unit test is not enough for changes involving TCC permissions, event delivery, screen capture, audio, or multiple displays. Test the signed app manually as well.

### Manual macOS checklist

For native interaction changes, verify the relevant items:

- The menu reports Input Monitoring, Microphone, Speech Recognition, and Screen Recording correctly.
- Granting Input Monitoring while the app is open activates Fn–Option without an unrelated permission prompt.
- Tapping Fn–Option opens the text composer.
- Holding and releasing Fn–Option records and submits dictation.
- The circular reticle marks the exact point selected when Fn–Option is pressed.
- Moving the pointer to another display does not move capture away from the selected display.
- Provider-generated target guidance appears only when `point` is returned.
- A drawn mark appears only when the provider returns `strokes`: the companion travels to the start of the first stroke, strokes each one on in turn, and only then names it.
- A response with neither a point nor a stroke still shows the complete conversational answer beside the cursor.
- **Speak responses** is off by default; enabling it persists and permits speech, while disabling it stops current and future speech.
- The complete teaching answer remains visible when spoken responses are disabled.
- The app returns to idle after cancellation, timeout, provider failure, or permission denial.
- Rebuilding with the stable local identity does not discard existing privacy grants.

## Adding tests

Add one focused test when a change introduces non-trivial branching, parsing, coordinate conversion, lifecycle behavior, or validation. Prefer deterministic unit tests over tests that depend on a live model, paid API, microphone, or macOS permission database.

Do not make the default test suite call Anthropic or require Ollama. Manual model checks should use a clearly selected provider and must not commit outputs containing screenshots or user data.

## Security and privacy

- Never commit `.env`, API keys, auth profiles, certificates, private keys, screenshots, recordings, or transcripts.
- Do not log full image data URLs, authorization headers, or provider credentials.
- Treat questions, screenshots, provider output, and Worker requests as untrusted input.
- Keep the server's request-size checks, schema validation, and timeouts intact when changing routes.
- Document any change that sends new data off-device or captures data earlier or more often.
- Use synthetic or intentionally public images in tests and bug reports.
- Report a suspected vulnerability privately to the repository owner rather than opening a public issue with exploit details.

## Pull requests

A pull request should include:

- a short explanation of the user-visible problem and the chosen fix;
- the provider and macOS versions used for testing when relevant;
- automated test results;
- manual test results for permission, capture, shortcut, microphone, or display changes;
- screenshots or recordings only when they contain no private information;
- documentation updates for changed setup or behavior.

Before requesting review:

```bash
npm run check
npm run mac:test
npm run mac:build
git diff --check
```

If a command cannot run in your environment, state which command was skipped and why. Do not report it as passing.
