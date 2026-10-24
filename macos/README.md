# ScreenSage for macOS

A native menu-bar companion that follows the system pointer across displays. It captures the display under the pointer only after a question is submitted, sends one compressed frame to the local ScreenSage server, moves to an optional model-provided point, and speaks the answer with macOS speech synthesis.

## Build and run

```bash
npm run build
npm start
npm run mac:build
open build/ScreenSage.app
```

The first screen question triggers macOS Screen Recording permission. The app expects the existing local server at `http://127.0.0.1:3000`; keep `ANTHROPIC_API_KEY` on that server, never in the app bundle.

Use the menu-bar icon or press Control–Option–Return from any app. The prompt opens beside the current pointer.
