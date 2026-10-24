# ScreenSage for macOS

A native menu-bar companion that follows the system pointer across displays. It captures the display under the pointer only after a question is submitted, sends one compressed frame to the local ScreenSage server, moves to an optional model-provided point, and speaks the answer with macOS speech synthesis.

## Build and run

```bash
npm run build
npm start
npm run mac:build
open build/ScreenSage.app
```

On first launch, allow ScreenSage in **System Settings → Privacy & Security → Accessibility**, then relaunch it. The first voice question also requests Microphone and Speech Recognition access; the first screen question requests Screen Recording access.

Hold Control–Option from any app while speaking, then release to capture the display under the pointer and submit the transcript. The menu-bar button remains available for typed questions. The app expects the local server at `http://127.0.0.1:3000`; keep `ANTHROPIC_API_KEY` on that server, never in the app bundle.
