import { clampPoint, mapPoint, normalizeState, trimMessages } from "/core.mjs";

const root = document.querySelector("#app");
const toastRegion = document.querySelector("#toast-region");
const storageKey = "screensage.state.v1";
let stream = null;
let recognition = null;
let listening = false;
let busy = false;
let activePoint = null;
let state = loadState();

function loadState() {
  try {
    return normalizeState(JSON.parse(localStorage.getItem(storageKey)));
  } catch {
    return normalizeState(null);
  }
}

function saveState() {
  try {
    localStorage.setItem(storageKey, JSON.stringify(state));
    return true;
  } catch {
    return false;
  }
}

function escapeHtml(value) {
  return String(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#039;");
}

function brand(compact = false) {
  return `<a class="brand" href="/" data-route aria-label="ScreenSage home">
    <span class="brand-mark" aria-hidden="true"><span></span></span>
    ${compact ? "" : "<span>ScreenSage</span>"}
  </a>`;
}

function header() {
  return `<header class="site-header">
    ${brand()}
    <nav aria-label="Primary">
      <a href="/app" data-route ${location.pathname === "/app" ? 'aria-current="page"' : ""}>Workspace</a>
      <a href="/settings" data-route ${location.pathname === "/settings" ? 'aria-current="page"' : ""}>Preferences</a>
    </nav>
  </header>`;
}

function welcomePage() {
  const supported = Boolean(navigator.mediaDevices?.getDisplayMedia);
  return `<main id="main" class="welcome-shell">
    <section class="welcome-card" aria-labelledby="welcome-title">
      <div class="welcome-copy">
        <p class="eyebrow">Your screen, explained</p>
        <h1 id="welcome-title">Get unstuck without leaving your work.</h1>
        <p class="lede">Choose a window, ask by voice or text, and get a clear answer grounded in what you can see.</p>
        <div class="welcome-actions">
          <button class="button primary large" id="begin-button" ${supported ? "" : "disabled"}>Open workspace <span aria-hidden="true">→</span></button>
          <a class="button secondary large" href="#privacy">How sharing works</a>
        </div>
        ${supported ? "" : '<p class="inline-error" role="alert">This browser cannot share a screen. Try a current desktop browser.</p>'}
      </div>
      <div class="hero-visual" aria-label="ScreenSage answer preview">
        <div class="mock-window">
          <div class="mock-toolbar"><i></i><i></i><i></i><span>Project board</span></div>
          <div class="mock-canvas">
            <div class="mock-sidebar"></div>
            <div class="mock-content"><b></b><b></b><b></b><b></b></div>
            <div class="mock-point"><span></span><em>Start here</em></div>
          </div>
        </div>
        <div class="answer-card"><span class="spark" aria-hidden="true">✦</span><p>The export control is in the upper-right corner of this panel.</p></div>
      </div>
    </section>
    <section class="trust-strip" id="privacy" aria-labelledby="privacy-title">
      <div><span class="trust-icon" aria-hidden="true">01</span><h2 id="privacy-title">You choose the view</h2><p>Your browser always shows a system picker before sharing starts.</p></div>
      <div><span class="trust-icon" aria-hidden="true">02</span><h2>One frame per question</h2><p>ScreenSage captures only when you ask and does not save images locally.</p></div>
      <div><span class="trust-icon" aria-hidden="true">03</span><h2>Stop at any time</h2><p>End sharing from the workspace or your browser’s sharing indicator.</p></div>
    </section>
  </main>`;
}

function messageMarkup(message) {
  const point = message.point ? `<span class="message-point">Point: ${escapeHtml(message.point.label)}</span>` : "";
  return `<article class="message ${message.role}" aria-label="${message.role === "person" ? "You" : "ScreenSage"}">
    <span class="message-author">${message.role === "person" ? "You" : "ScreenSage"}</span>
    <p>${escapeHtml(message.text)}</p>${point}
  </article>`;
}

function appPage() {
  const sharing = Boolean(stream);
  const speechSupported = Boolean(window.SpeechRecognition || window.webkitSpeechRecognition);
  const messages = state.messages.length
    ? state.messages.map(messageMarkup).join("")
    : `<div class="empty-chat"><span aria-hidden="true">✦</span><h2>What are you looking at?</h2><p>Share a window, then ask where to click, what an error means, or how to finish a task.</p></div>`;

  return `${header()}<main id="main" class="workspace-shell">
    <section class="screen-panel" aria-labelledby="screen-title">
      <div class="panel-heading">
        <div><p class="eyebrow">Live context</p><h1 id="screen-title">Shared screen</h1></div>
        <div class="capture-actions">
          <span class="status-pill ${sharing ? "active" : ""}"><i></i>${sharing ? "Sharing" : "Not sharing"}</span>
          <button class="button ${sharing ? "quiet" : "primary"}" id="share-button">${sharing ? "Stop sharing" : "Choose a screen"}</button>
        </div>
      </div>
      <div class="screen-stage" id="screen-stage">
        ${sharing ? '<video id="screen-video" autoplay muted playsinline></video><div class="point-marker" id="point-marker" hidden><span></span><b></b></div>' : `<div class="screen-empty"><div class="screen-empty-icon" aria-hidden="true">⌁</div><h2>No screen selected</h2><p>Pick a window or display. Nothing is captured until you send a question.</p><button class="button primary" id="empty-share-button">Choose a screen</button></div>`}
      </div>
      <p class="capture-note"><span aria-hidden="true">●</span> A single compressed frame is sent with each question. Audio is not recorded.</p>
    </section>

    <section class="conversation-panel" aria-labelledby="conversation-title">
      <div class="conversation-heading"><div><p class="eyebrow">Guide</p><h2 id="conversation-title">Conversation</h2></div><button class="icon-button" id="speech-button" aria-label="${state.preferences.speakAnswers ? "Turn spoken answers off" : "Turn spoken answers on"}" aria-pressed="${state.preferences.speakAnswers}">${state.preferences.speakAnswers ? "◖))" : "◖×"}</button></div>
      <div class="conversation-log" id="conversation-log" role="log" aria-live="polite">${messages}${busy ? '<div class="thinking" role="status"><i></i><i></i><i></i><span>Reading the screen…</span></div>' : ""}</div>
      <form class="composer" id="composer-form">
        <label for="question">Ask about this screen</label>
        <textarea id="question" name="question" rows="2" maxlength="1000" placeholder="Where do I change this setting?" ${busy ? "disabled" : ""}></textarea>
        <div class="composer-actions">
          <span class="shortcut">⌘ / Ctrl + Enter</span>
          <button class="icon-button mic ${listening ? "active" : ""}" id="mic-button" type="button" aria-label="${listening ? "Stop listening" : "Ask by voice"}" aria-pressed="${listening}" ${speechSupported && !busy ? "" : "disabled"}>${listening ? "■" : "●"}</button>
          <button class="button primary" type="submit" ${busy ? "disabled" : ""}>${busy ? "Working…" : "Ask"}</button>
        </div>
        ${speechSupported ? "" : '<p class="field-note">Voice recognition is not available in this browser. Typed questions still work.</p>'}
      </form>
    </section>
  </main>`;
}

function settingsPage() {
  return `${header()}<main id="main" class="settings-shell">
    <a class="back-link" href="/app" data-route>← Back to workspace</a>
    <div class="settings-heading"><p class="eyebrow">Preferences</p><h1>Make it work your way.</h1><p>These choices stay in this browser. No account is required.</p></div>
    <section class="settings-card" aria-label="Assistant preferences">
      <label class="setting-row"><span><strong>Speak answers aloud</strong><small>Read each completed answer using your browser’s selected voice.</small></span><input type="checkbox" id="speak-toggle" ${state.preferences.speakAnswers ? "checked" : ""}></label>
      <label class="setting-row"><span><strong>Ask to share when needed</strong><small>Open the browser’s screen picker if you send a question without an active share.</small></span><input type="checkbox" id="capture-toggle" ${state.preferences.autoCapture ? "checked" : ""}></label>
    </section>
    <section class="settings-card privacy-card" aria-labelledby="data-title">
      <div><h2 id="data-title">Local conversation data</h2><p>Question and answer text is kept in this browser so you can return to it. Screen frames and audio are never placed in browser storage.</p></div>
      <button class="button danger" id="clear-button" ${state.messages.length ? "" : "disabled"}>Clear conversation</button>
    </section>
    <section class="settings-card privacy-card" aria-labelledby="boundary-title">
      <div><h2 id="boundary-title">What leaves this device</h2><p>For each question, this server receives your question and one compressed image. It passes both to Anthropic for the answer. Review your deployment’s provider retention settings before public launch.</p></div>
      <span class="status-pill active"><i></i>Explicit capture only</span>
    </section>
  </main>`;
}

function designPage() {
  return `${header()}<main id="main" class="design-shell">
    <div class="settings-heading"><p class="eyebrow">System check</p><h1>Interface primitives</h1><p>A compact gallery for color, type, controls, and states.</p></div>
    <section class="design-section"><h2>Buttons</h2><div class="design-row"><button class="button primary">Primary</button><button class="button secondary">Secondary</button><button class="button quiet">Quiet</button><button class="button danger">Danger</button><button class="button primary" disabled>Disabled</button></div></section>
    <section class="design-section"><h2>Status</h2><div class="design-row"><span class="status-pill"><i></i>Not sharing</span><span class="status-pill active"><i></i>Sharing</span><span class="status-pill warning"><i></i>Needs permission</span><span class="status-pill error"><i></i>Unavailable</span></div></section>
    <section class="design-section"><h2>Conversation</h2><div class="design-chat"><article class="message person"><span class="message-author">You</span><p>Where can I export this project?</p></article><article class="message assistant"><span class="message-author">ScreenSage</span><p>Open the menu at the upper right, then choose the export option.</p><span class="message-point">Point: Upper-right menu</span></article></div></section>
    <section class="design-section"><h2>Input</h2><div class="input-grid"><label>Default<textarea rows="2" placeholder="Ask about this screen"></textarea></label><label class="error-field">Error<textarea rows="2">A question that needs attention</textarea><small>Add a shared screen first.</small></label><label>Disabled<textarea rows="2" disabled>Unavailable</textarea></label></div></section>
  </main>`;
}

function render() {
  const path = location.pathname;
  document.title = `${path === "/" ? "ScreenSage" : path === "/app" ? "Workspace" : path === "/settings" ? "Preferences" : "Design System"} · ScreenSage`;
  root.innerHTML = path === "/app" ? appPage() : path === "/settings" ? settingsPage() : path === "/design" ? designPage() : welcomePage();
  bindPage();
}

function bindPage() {
  document.querySelectorAll("[data-route]").forEach((link) => link.addEventListener("click", navigate));
  document.querySelector("#begin-button")?.addEventListener("click", () => {
    state.preferences.hasSeenWelcome = true;
    saveState();
    go("/app");
  });

  document.querySelector("#share-button")?.addEventListener("click", () => (stream ? stopShare() : startShare()));
  document.querySelector("#empty-share-button")?.addEventListener("click", startShare);
  document.querySelector("#composer-form")?.addEventListener("submit", (event) => {
    event.preventDefault();
    sendQuestion(new FormData(event.currentTarget).get("question"));
  });
  document.querySelector("#question")?.addEventListener("keydown", (event) => {
    if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) event.currentTarget.form.requestSubmit();
  });
  document.querySelector("#mic-button")?.addEventListener("click", toggleListening);
  document.querySelector("#speech-button")?.addEventListener("click", () => {
    state.preferences.speakAnswers = !state.preferences.speakAnswers;
    if (!state.preferences.speakAnswers) speechSynthesis.cancel();
    saveState();
    render();
  });
  document.querySelector("#speak-toggle")?.addEventListener("change", (event) => {
    state.preferences.speakAnswers = event.currentTarget.checked;
    saveState();
    toast("Speech preference saved.");
  });
  document.querySelector("#capture-toggle")?.addEventListener("change", (event) => {
    state.preferences.autoCapture = event.currentTarget.checked;
    saveState();
    toast("Sharing preference saved.");
  });
  document.querySelector("#clear-button")?.addEventListener("click", () => {
    state.messages = [];
    activePoint = null;
    if (saveState()) toast("Conversation cleared.");
    render();
  });

  const video = document.querySelector("#screen-video");
  if (video && stream) {
    video.srcObject = stream;
    video.addEventListener("loadedmetadata", positionPoint, { once: true });
  }
  requestAnimationFrame(() => {
    positionPoint();
    const log = document.querySelector("#conversation-log");
    if (log) log.scrollTop = log.scrollHeight;
  });
}

function navigate(event) {
  if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
  event.preventDefault();
  go(event.currentTarget.getAttribute("href"));
}

function go(path) {
  history.pushState({}, "", path);
  render();
  window.scrollTo({ top: 0, behavior: "instant" });
}

async function startShare() {
  if (!navigator.mediaDevices?.getDisplayMedia) {
    toast("This browser cannot share a screen.", true);
    return false;
  }
  try {
    stream = await navigator.mediaDevices.getDisplayMedia({ video: { frameRate: 5 }, audio: false });
    stream.getVideoTracks()[0]?.addEventListener("ended", () => {
      stream = null;
      activePoint = null;
      render();
      toast("Screen sharing ended.");
    }, { once: true });
    render();
    toast("Screen sharing started.");
    return true;
  } catch (error) {
    if (error?.name !== "NotAllowedError") console.error(error);
    toast("Screen sharing was not started. You can try again when ready.", true);
    return false;
  }
}

function stopShare() {
  stream?.getTracks().forEach((track) => track.stop());
  stream = null;
  activePoint = null;
  render();
}

async function captureFrame() {
  const video = document.querySelector("#screen-video");
  if (!video) throw new Error("The shared screen is not ready yet.");
  if (!video.videoWidth || !video.videoHeight) {
    await new Promise((resolve) => {
      const timeout = window.setTimeout(resolve, 3000);
      video.addEventListener("loadedmetadata", () => {
        window.clearTimeout(timeout);
        resolve();
      }, { once: true });
    });
  }
  if (!video.videoWidth || !video.videoHeight) throw new Error("The shared screen is not ready yet.");
  const width = Math.min(1280, video.videoWidth);
  const height = Math.round(width * (video.videoHeight / video.videoWidth));
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  canvas.getContext("2d").drawImage(video, 0, 0, width, height);
  return canvas.toDataURL("image/jpeg", 0.72);
}

async function sendQuestion(rawQuestion) {
  const question = String(rawQuestion || "").trim();
  if (!question || busy) return;

  if (!stream) {
    if (!state.preferences.autoCapture) {
      toast("Choose a screen before asking a question.", true);
      return;
    }
    if (!(await startShare())) return;
  }

  let image;
  try {
    image = await captureFrame();
  } catch (error) {
    toast(error.message || "The shared screen is not ready.", true);
    return;
  }

  state.messages.push({ id: crypto.randomUUID(), role: "person", text: question, createdAt: new Date().toISOString() });
  state.messages = trimMessages(state.messages);
  busy = true;
  activePoint = null;
  saveState();
  render();

  try {
    const response = await fetch("/api/ask", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ question, image }),
    });
    const result = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error(result.error || "The assistant could not answer.");

    const point = clampPoint(result.point);
    activePoint = point;
    state.messages.push({ id: crypto.randomUUID(), role: "assistant", text: result.answer, point, createdAt: new Date().toISOString() });
    state.messages = trimMessages(state.messages);
    saveState();
    if (state.preferences.speakAnswers) speak(result.answer);
  } catch (error) {
    toast(error.message || "The assistant could not answer.", true);
  } finally {
    busy = false;
    render();
  }
}

function toggleListening() {
  if (listening) {
    recognition?.stop();
    return;
  }
  const Recognition = window.SpeechRecognition || window.webkitSpeechRecognition;
  if (!Recognition) return;

  recognition = new Recognition();
  recognition.lang = navigator.language || "en-US";
  recognition.interimResults = false;
  recognition.maxAlternatives = 1;
  recognition.addEventListener("start", () => {
    listening = true;
    render();
  });
  recognition.addEventListener("end", () => {
    listening = false;
    render();
  });
  recognition.addEventListener("error", (event) => {
    if (event.error !== "aborted") toast("Voice input is unavailable. You can type instead.", true);
  });
  recognition.addEventListener("result", (event) => {
    const transcript = event.results[0]?.[0]?.transcript?.trim();
    if (transcript) sendQuestion(transcript);
  });
  recognition.start();
}

function speak(text) {
  if (!("speechSynthesis" in window)) return;
  speechSynthesis.cancel();
  const utterance = new SpeechSynthesisUtterance(text);
  utterance.rate = 1.02;
  speechSynthesis.speak(utterance);
}

function positionPoint() {
  const marker = document.querySelector("#point-marker");
  const stage = document.querySelector("#screen-stage");
  const video = document.querySelector("#screen-video");
  if (!marker || !stage || !video || !activePoint) {
    if (marker) marker.hidden = true;
    return;
  }
  const position = mapPoint(activePoint, stage.clientWidth, stage.clientHeight, video.videoWidth, video.videoHeight);
  if (!position) return;
  marker.style.left = `${position.left}px`;
  marker.style.top = `${position.top}px`;
  marker.querySelector("b").textContent = position.label;
  marker.hidden = false;
}

function toast(message, error = false) {
  const node = document.createElement("div");
  node.className = `toast ${error ? "error" : ""}`;
  node.setAttribute("role", error ? "alert" : "status");
  node.textContent = message;
  toastRegion.replaceChildren(node);
  window.setTimeout(() => node.remove(), 4200);
}

window.addEventListener("popstate", render);
window.addEventListener("resize", positionPoint);
render();
