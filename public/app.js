import { clampPoint, mapPoint, normalizeState, trimMessages } from "/core.mjs";

const root = document.querySelector("#app");
const toastRegion = document.querySelector("#toast-region");
const storageKey = "screensage.state.v1";
const onboardingStorageKey = "glint.onboarding.v1";
const deviceStorageKey = "glint.device.v1";
let stream = null;
let recognition = null;
let listening = false;
let busy = false;
let activePoint = null;
let onboardingState = loadOnboardingState();
let state = loadState();
let onboardingTarget = null;
let onboardingAnim = null;
let billing = null;
let usage = null;
let proProfile = null;

function stableId(key) {
  let value = localStorage.getItem(key);
  if (!value) {
    value = crypto.randomUUID().replaceAll("-", "");
    localStorage.setItem(key, value);
  }
  return value;
}

const deviceId = stableId(deviceStorageKey);

function loadOnboardingState() {
  try {
    const saved = JSON.parse(localStorage.getItem(onboardingStorageKey));
    return {
      current: Number.isInteger(saved?.current) ? Math.max(0, saved.current) : 0,
      seen: Array.isArray(saved?.seen) ? saved.seen.filter((item) => typeof item === "string") : [],
    };
  } catch {
    return { current: 0, seen: [] };
  }
}

function saveOnboardingState() {
  try {
    localStorage.setItem(onboardingStorageKey, JSON.stringify(onboardingState));
    return true;
  } catch {
    return false;
  }
}

const onboardingSteps = [
  {
    id: "meet",
    title: "Hi, I'm Glint.",
    body: "I live next to your cursor and can see what you see. Click my belly once and I'll tell you where I'm going first.",
    bubble: "i'm a small buddy who appears beside your cursor. one click is all i need to start talking.",
    targetHint: "Click me",
    characterMood: "attention",
  },
  {
    id: "share",
    title: "Show me a screen.",
    body: "Pick a window from the browser picker. I never look until you choose, and I only capture the one frame you send me.",
    bubble: "nothing leaves this computer without your click. the system picker always opens first, and i only see the frame you ask about.",
    targetHint: "Choose a screen",
    characterMood: "excited",
    appAction: "share",
  },
  {
    id: "ask",
    title: "Ask me anything on it.",
    body: "Point at a label, a button, an error, or a setting and tell me what you want. I'll answer in the same place.",
    bubble: "one frame, one question, one clear answer. i don't save the picture. i just read what you pointed at and tell you the next thing.",
    targetHint: "Ask by typing",
    characterMood: "bump",
    appAction: "ask",
  },
  {
    id: "finish",
    title: "That's the whole of it.",
    body: "You've met me, shared a screen, and asked a question. You can leave the workspace now and I'll keep doing this whenever you come back.",
    bubble: "that's it, really. click to begin when you're ready — i'll remember the rest.",
    targetHint: "Begin on the workspace",
    characterMood: "celebrate",
    appAction: "begin",
  },
];

function shouldShowOnboarding() {
  if (onboardingState.current >= onboardingSteps.length) return false;
  return true;
}

function currentOnboardingStep() {
  return onboardingSteps[onboardingState.current] ?? onboardingSteps[onboardingSteps.length - 1];
}

async function advanceOnboarding() {
  const step = currentOnboardingStep();
  if (step) onboardingState.seen.push(step.id);
  if (onboardingState.current < onboardingSteps.length) onboardingState.current += 1;
  if (!saveOnboardingState()) return;
  if (onboardingState.current >= onboardingSteps.length) {
    finishOnboarding();
    return;
  }
  render();
  await waitForAnimReady();
  startStep(onboardingSteps[onboardingState.current]);
}

function startStep(step) {
  onboardingTarget = null;
  onboardingAnim = null;
  const curtain = document.getElementById("onboarding-curtain");
  if (curtain) {
    curtain.classList.add("open");
    document.body.classList.add("onboarding-open");
  }
  const character = document.querySelector(".onboarding-character");
  if (character) {
    character.classList.remove("sitting", "attention", "bump", "celebrate", "excited");
    void character.offsetWidth;
    if (step.characterMood) character.classList.add(step.characterMood);
  }
  if (step.appAction === "share" && step.appActionTrigger) {
    activateAppActionTrigger(step.appActionTrigger);
  }
}

async function finishOnboarding() {
  const curtain = document.getElementById("onboarding-curtain");
  if (curtain) {
    curtain.classList.remove("open");
    document.body.classList.remove("onboarding-open");
  }
  onboardingState = { current: onboardingSteps.length, seen: onboardingState.seen };
  saveOnboardingState();
  saveCoreState();
  render();
  await new Promise((resolve) => window.setTimeout(resolve, 60));
  if (onboardingSteps.find((s) => s.appAction === "share")) {
    await handleAppActionTrigger("share");
  }
}

async function waitForAnimReady() {
  return new Promise((resolve) => window.requestAnimationFrame(() => window.requestAnimationFrame(resolve)));
}

function activateAppActionTrigger(triggerId) {
  if (triggerId && document.getElementById(triggerId)) {
    outlineUntilStep(onboardingSteps[onboardingState.current].id, triggerId);
  }
}

async function handleAppActionTrigger(action) {
  if (action === "share") {
    if (!navigator.mediaDevices?.getDisplayMedia) {
      toast("Screen sharing is not available in this browser.", true);
      return;
    }
    try {
      stream = await navigator.mediaDevices.getDisplayMedia({ video: { frameRate: 5 }, audio: false });
      stream.getVideoTracks()[0]?.addEventListener("ended", () => {
        stream = null;
        render();
      }, { once: true });
      render();
    } catch (error) {
      if (error?.name !== "NotAllowedError") console.error(error);
    }
  }
}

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

function saveCoreState() {
  state.preferences.hasSeenWelcome = true;
  saveState();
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
  return `<a class="brand" href="/" data-route aria-label="Glint home">
    <span class="brand-mark" aria-hidden="true"><span></span></span>
    ${compact ? "" : "<span>Glint</span>"}
  </a>`;
}

function header() {
  return `<header class="site-header">
    ${brand()}
    <nav aria-label="Primary">
      <a href="/app" data-route ${location.pathname === "/app" ? 'aria-current="page"' : ""}>Workspace</a>
      <a href="/notes">Notes</a>
      <a href="/pro" data-route ${location.pathname === "/pro" ? 'aria-current="page"' : ""}>Pro</a>
      ${location.pathname === "/" ? '<a href="#pricing">Pricing</a>' : ""}
      <a href="/settings" data-route ${location.pathname === "/settings" ? 'aria-current="page"' : ""}>Preferences</a>
    </nav>
  </header>`;
}

function welcomePage() {
  return `<main id="main" class="landing-shell">
    <nav class="landing-nav" aria-label="Primary">
      ${brand()}
      <div><a href="#product">Product</a><a href="#privacy">Privacy</a><a href="#pricing">Pricing</a><a class="download-link" href="/downloads/Glint.dmg" download>Download for Mac</a></div>
    </nav>

    <section class="landing-hero" aria-labelledby="welcome-title">
      <div class="hero-copy reveal-group">
        <h1 id="welcome-title" class="reveal">Class notes<br>that teach.</h1>
        <p class="hero-lede reveal">Glint records your class, builds visual notes, guides you one step at a time, and quizzes only what it taught.</p>
        <div class="hero-actions reveal">
          <a class="download-button" href="/downloads/Glint.dmg" download>Download for Mac</a>
          <a class="text-link" href="#product">See how it works</a>
        </div>
        <p class="hero-assurance reveal">For Apple silicon Macs · notes stay on your device</p>
      </div>
      <div class="hero-stage" aria-label="Glint Notes preview">
        <div class="hero-ring" aria-hidden="true"><span></span></div>
        <div class="hero-status hero-status-live" aria-hidden="true"><i></i><span>Recording class</span><b>14:32</b></div>
        <div class="hero-status hero-status-saved" aria-hidden="true"><span>Notes ready</span><b>Saved locally</b></div>
        <div class="notes-fragment hero-fragment shutter" data-ui>
          <div class="fragment-sidebar"><b>Glint Notes</b><span class="active">Notes</span><span>Draw &amp; diagram</span><span>Record class</span><span>Tutor</span><span>Lesson history</span><span>Quiz</span><span>Plan &amp; usage</span></div>
          <div class="fragment-note">
            <div class="fragment-meta"><span>Document · Music history</span><span>Saved automatically</span></div>
            <h2>Baroque vs Classical</h2>
            <p>Classical phrases favor symmetry, balance, and regular cadences.</p>
            <div class="phrase-row"><span>4 measures</span><i></i><span>cadence</span><i></i><span>4 measures</span></div>
            <div class="fragment-callout"><b>Key idea</b><span>Baroque phrases spin outward. Classical phrases resolve in balanced groups.</span></div>
          </div>
          <div class="fragment-tutor"><b>AI tutor · Classical music</b><p>What makes the second phrase feel like a reply to the first?</p><button type="button">Teach me the next idea</button><small>Quiz only uses concepts taught here.</small></div>
        </div>
      </div>
    </section>

    <section class="product-demo" id="product" aria-labelledby="product-title">
      <div class="demo-copy reveal-group">
        <h2 id="product-title" class="reveal">Four useful forms.</h2>
        <p class="reveal">Choose a stage to see how the same lesson moves from sound to understanding.</p>
        <div class="demo-tabs reveal" role="tablist" aria-label="Learning stages">
          <button type="button" role="tab" aria-selected="true" data-demo="record">Record</button>
          <button type="button" role="tab" aria-selected="false" data-demo="notes">Notes</button>
          <button type="button" role="tab" aria-selected="false" data-demo="tutor">Tutor</button>
          <button type="button" role="tab" aria-selected="false" data-demo="quiz">Quiz</button>
        </div>
      </div>
      <div class="demo-circle reveal" data-demo-stage data-state="record" data-ui>
        <div class="demo-state is-active" data-demo-panel="record"><span class="record-time">14:32</span><div class="audio-bars" aria-hidden="true">${Array.from({ length: 18 }, (_, index) => `<i style="--bar:${(index * 7) % 17}"></i>`).join("")}</div><p>Listening for key ideas</p></div>
        <div class="demo-state" data-demo-panel="notes" hidden><h3>Slide symmetry</h3><p>Repeat the same melodic shape from a new starting note.</p><div class="note-sequence"><b>C D E</b><span>→</span><b>D E F</b><span>→</span><b>E F G</b></div></div>
        <div class="demo-state" data-demo-panel="tutor" hidden><h3>Try the next step</h3><p>If the first melody rises C–D–E, which notes keep that shape one step higher?</p><span class="tutor-prompt">Press Fn–Option when you have tried it.</span></div>
        <div class="demo-state" data-demo-panel="quiz" hidden><span class="quiz-score">86%</span><h3>Strong understanding</h3><p>7 concepts mastered · 2 ready to review</p></div>
      </div>
    </section>

    <section class="process-section" aria-labelledby="process-title">
      <h2 id="process-title" class="reveal">From lecture to recall</h2>
      <div class="process-bar reveal-group">
        <article class="process-step reveal"><b>During class</b><p>Record while you listen.</p></article>
        <article class="process-step reveal"><b>After class</b><p>Receive structured notes and diagrams.</p></article>
        <article class="process-step reveal"><b>While studying</b><p>Get one useful hint at a time.</p></article>
        <article class="process-step reveal"><b>Before the exam</b><p>Quiz only the material you learned.</p></article>
      </div>
    </section>

    <section class="learning-proof" aria-labelledby="learning-title">
      <div class="proof-heading reveal-group"><h2 id="learning-title" class="reveal">Built for learning.</h2><p class="reveal">The product does not stop at transcription. It stays with the lesson until you can explain it yourself.</p></div>
      <div class="proof-mosaic">
        <article class="proof-panel proof-notes reveal" data-ui><span>Visual notes</span><h3>Mirror symmetry</h3><div class="mirror-notes"><b>C D E F</b><i></i><b>F E D C</b></div><p>The second phrase reflects the first in reverse order.</p></article>
        <article class="proof-panel proof-guide reveal" data-ui><span>Step-by-step guide</span><h3>Check the first move</h3><p>Glint waits for your result before moving to the next step.</p><button type="button">I tried it</button></article>
        <article class="proof-panel proof-history reveal" data-ui><span>Lesson history</span><h3>Classical music</h3><ul><li><b>Phrase structure</b><span>Mastered</span></li><li><b>Cadences</b><span>Review</span></li><li><b>Symmetry</b><span>Learning</span></li></ul><button type="button">Continue lesson</button></article>
        <article class="proof-panel proof-quiz reveal" data-ui><span>Grounded quiz</span><h3>Why more cadences?</h3><label><input type="radio" name="preview-answer"> To create symmetry</label><label><input type="radio" name="preview-answer"> To add ornamentation</label></article>
      </div>
    </section>

    <section class="local-privacy" id="privacy" aria-labelledby="privacy-title">
      <div class="privacy-ring" aria-hidden="true"><span></span></div>
      <div class="local-privacy-copy reveal-group"><h2 id="privacy-title" class="reveal">Your learning<br>stays yours.</h2><p class="reveal">Notes, drawings, lesson history, and recordings save to your local Glint folder. The Mac app runs its screen tutor with a private on-device model.</p><ul class="privacy-facts reveal"><li><b>Local documents</b><span>Readable Markdown files</span></li><li><b>Private tutoring</b><span>On-device model</span></li><li><b>No account</b><span>Start immediately</span></li></ul><a class="text-link reveal" href="/notes">Open Glint Notes</a></div>
    </section>

    ${pricingSection()}

    <section class="faq-section" aria-labelledby="faq-title">
      <h2 id="faq-title" class="reveal">Questions</h2>
      <div class="faq-list reveal-group">
        <details class="reveal" name="faq"><summary>Does Glint give me the answer?</summary><p>No. It teaches with progressive hints, checks your attempt, and advances only when the step is complete.</p></details>
        <details class="reveal" name="faq"><summary>Where are my documents saved?</summary><p>Your notes, recordings, drawings, and lesson history are stored locally in the Glint folder on your Mac.</p></details>
        <details class="reveal" name="faq"><summary>Does the Mac app require an account?</summary><p>No account is required for the local screen tutor. The on-device model downloads to Application Support on first use.</p></details>
        <details class="reveal" name="faq"><summary>Which Macs are supported?</summary><p>The current build supports Apple silicon Macs running macOS 14 or later.</p></details>
      </div>
    </section>

    <section class="download-section" aria-labelledby="download-title">
      <div class="download-copy reveal-group"><h2 id="download-title" class="reveal">Tutor at your cursor.</h2><a class="download-button reveal" href="/downloads/Glint.dmg" download>Download for Mac</a><p class="reveal">Apple silicon · macOS 14 or later · 14.1 MB</p></div>
      <ol class="install-flow reveal" aria-label="Installation steps"><li><b>Open</b><span>Open the Glint DMG.</span></li><li><b>Move</b><span>Drag Glint to Applications.</span></li><li><b>Allow</b><span>Grant the four setup permissions.</span></li></ol>
    </section>

    <footer class="glint-footer">
      <div class="footer-mark" aria-hidden="true"><span></span><b>GLINT</b></div>
      <div class="footer-row">${brand()}<nav aria-label="Footer"><a href="#product">Product</a><a href="#pricing">Pricing</a><a href="#privacy">Privacy</a><a href="/downloads/Glint.dmg" download>Download</a></nav><small>© ${new Date().getFullYear()} Glint</small></div>
    </footer>
  </main>`;
}

function pricingSection() {
  const pro = billing?.plans?.find((plan) => plan.id === "pro");
  const free = billing?.plans?.find((plan) => plan.id === "free");
  if (!pro || !free) return "";
  const limitRows = (plan) => `<ul>
    <li><strong>${plan.limits.lessonsPerFiveHours}</strong> lessons per rolling 5 hours</li>
    <li><strong>${plan.limits.lessonsPerDay}</strong> lessons per day</li>
    <li><strong>${plan.limits.turnsPerLesson}</strong> guided turns per lesson</li>
    <li><strong>${plan.limits.screenshotsPerLesson}</strong> screenshots per lesson</li>
    <li><strong>Unlimited</strong> offline notes, history, cards, and review</li>
  </ul>`;
  return `<section class="landing-pricing" id="pricing" aria-label="Pricing">
    <article class="price-field price-free reveal-group"><h2 class="reveal">Free</h2><p class="reveal">Useful every day, with firm hosted-AI cost protection.</p><div class="price-bottom reveal"><strong>₹0</strong><span>per month</span><a href="/notes">Start free</a></div><div class="price-details">${limitRows(free)}</div></article>
    <article class="price-field price-pro reveal-group"><h2 class="reveal">Pro</h2><p class="reveal">More room for long classes and serious study sessions. No weekly limit.</p><div class="price-bottom reveal"><strong>₹${pro.priceInrMonthly.toLocaleString("en-IN")}</strong><span>per month</span>${billing.current === "pro" ? '<span class="current-plan">Current plan</span>' : `${billing.salesEmail ? `<a href="mailto:${escapeHtml(billing.salesEmail)}?subject=Glint%20Pro">Get payment details</a>` : '<span>Manual activation</span>'}<a href="/pro" data-route>Open Pro dashboard</a>`}</div><div class="price-details">${limitRows(pro)}</div></article>
  </section>`;
}

function messageMarkup(message) {
  const point = message.point ? `<span class="message-point">Point: ${escapeHtml(message.point.label)}</span>` : "";
  return `<article class="message ${message.role}" aria-label="${message.role === "person" ? "You" : "Glint"}">
    <span class="message-author">${message.role === "person" ? "You" : "Glint"}</span>
    <p>${escapeHtml(message.text)}</p>${point}
  </article>`;
}

function appPage() {
  const sharing = Boolean(stream);
  const speechSupported = Boolean(window.SpeechRecognition || window.webkitSpeechRecognition);
  const messages = state.messages.length
    ? state.messages.map(messageMarkup).join("")
    : `<div class="empty-chat"><span aria-hidden="true">✦</span><h2>What are you looking at?</h2><p>Share a window, then ask where to click, what an error means, or how to finish a task.</p></div>`;

  const usageBar = usage ? `<aside class="usage-banner" aria-label="Plan usage"><span><strong>${usage.plan === "pro" ? "Pro" : "Free"}</strong> · ${usage.fiveHour.used}/${usage.fiveHour.limit} lessons in 5 hours · ${usage.daily.used}/${usage.daily.limit} today</span>${usage.plan === "pro" ? "" : '<a href="/#pricing">Upgrade</a>'}</aside>` : "";
  return `${header()}${usageBar}<main id="main" class="workspace-shell">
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
      <div class="conversation-heading"><div><p class="eyebrow">Guide</p><h2 id="conversation-title">Conversation</h2></div><div class="conversation-tools"><button class="button quiet" id="new-lesson-button" type="button">New lesson</button><button class="icon-button" id="speech-button" aria-label="${state.preferences.speakAnswers ? "Turn spoken answers off" : "Turn spoken answers on"}" aria-pressed="${state.preferences.speakAnswers}">${state.preferences.speakAnswers ? "◖))" : "◖×"}</button></div></div>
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

function proPage() {
  const active = Boolean(proProfile?.active);
  const expiry = proProfile?.expiresAt
    ? new Intl.DateTimeFormat(undefined, { day: "numeric", month: "long", year: "numeric" }).format(new Date(proProfile.expiresAt))
    : "—";
  return `${header()}<main id="main" class="settings-shell pro-dashboard">
    <a class="back-link" href="/" data-route>← Back to Glint</a>
    <div class="settings-heading"><p class="eyebrow">Pro dashboard</p><h1>${active ? `Welcome, ${escapeHtml(proProfile.username || "learner")}.` : "Activate Glint Pro."}</h1><p>Your username and Pro key connect this device to your private entitlement record. The key itself is never stored.</p></div>
    ${active ? `<section class="settings-card pro-status-card" aria-label="Pro status"><div><span class="status-pill active"><i></i>Pro active</span><h2>${escapeHtml(proProfile.username || "Glint learner")}</h2><p>Access through ${expiry}. No weekly limit.</p></div><dl><div><dt>Five-hour lessons</dt><dd>${usage?.fiveHour?.used ?? 0} / ${usage?.fiveHour?.limit ?? 15}</dd></div><div><dt>Daily lessons</dt><dd>${usage?.daily?.used ?? 0} / ${usage?.daily?.limit ?? 30}</dd></div></dl></section>` : `<section class="settings-card"><form id="pro-login-form" class="pro-login-form"><label><span>Username</span><input id="pro-username" name="username" required minlength="3" maxlength="32" autocomplete="username" placeholder="your_username"></label><label><span>Pro key</span><input id="pro-code" name="code" required autocomplete="one-time-code" type="password" placeholder="glint_pro_…"></label><button class="button primary" type="submit">Activate Pro</button></form>${billing?.salesEmail ? `<p class="field-note">Need a key? <a href="mailto:${escapeHtml(billing.salesEmail)}?subject=Glint%20Pro">Request payment details</a>.</p>` : '<p class="field-note">Pro keys are issued manually after payment.</p>'}</section>`}
    <section class="settings-card privacy-card"><div><h2>Private by design</h2><p>The database stores your username, a hash of the Pro key, device binding, status, and expiry. It does not store screenshots, questions, or answers.</p></div></section>
  </main>`;
}

function designPage() {
  return `${header()}<main id="main" class="design-shell">
    <div class="settings-heading"><p class="eyebrow">System check</p><h1>Interface primitives</h1><p>A compact gallery for color, type, controls, and states.</p></div>
    <section class="design-section"><h2>Buttons</h2><div class="design-row"><button class="button primary">Primary</button><button class="button secondary">Secondary</button><button class="button quiet">Quiet</button><button class="button danger">Danger</button><button class="button primary" disabled>Disabled</button></div></section>
    <section class="design-section"><h2>Status</h2><div class="design-row"><span class="status-pill"><i></i>Not sharing</span><span class="status-pill active"><i></i>Sharing</span><span class="status-pill warning"><i></i>Needs permission</span><span class="status-pill error"><i></i>Unavailable</span></div></section>
    <section class="design-section"><h2>Conversation</h2><div class="design-chat"><article class="message person"><span class="message-author">You</span><p>Where can I export this project?</p></article><article class="message assistant"><span class="message-author">Glint</span><p>Open the menu at the upper right, then choose the export option.</p><span class="message-point">Point: Upper-right menu</span></article></div></section>
    <section class="design-section"><h2>Input</h2><div class="input-grid"><label>Default<textarea rows="2" placeholder="Ask about this screen"></textarea></label><label class="error-field">Error<textarea rows="2">A question that needs attention</textarea><small>Add a shared screen first.</small></label><label>Disabled<textarea rows="2" disabled>Unavailable</textarea></label></div></section>
  </main>`;
}

function render() {
  const path = location.pathname;
  document.title = `${path === "/" ? "Glint" : path === "/app" ? "Workspace" : path === "/pro" ? "Pro Dashboard" : path === "/settings" ? "Preferences" : "Design System"} · Glint`;
  root.innerHTML = path === "/app" ? appPage() : path === "/pro" ? proPage() : path === "/settings" ? settingsPage() : path === "/design" ? designPage() : welcomePage();
  bindPage();
}

function onboardingCurtainPage() {
  return `<main id="main" class="onboarding-main">
    ${curtain}
  </main>`;
}

function bindPage() {
  document.querySelectorAll("[data-route]").forEach((link) => link.addEventListener("click", navigate));
  document.querySelector("#begin-button")?.addEventListener("click", () => {
    state.preferences.hasSeenWelcome = true;
    saveState();
    go("/app");
  });
  document.querySelector("#pro-login-form")?.addEventListener("submit", (event) => {
    event.preventDefault();
    activateProCode(new FormData(event.currentTarget));
  });
  bindLandingMotion();
  bindLandingDemo();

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
  document.querySelector("#new-lesson-button")?.addEventListener("click", () => {
    state.messages = [];
    state.lessonId = null;
    activePoint = null;
    saveState();
    render();
    toast("New lesson ready.");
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
    state.lessonId = null;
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

function bindLandingDemo() {
  const stage = document.querySelector("[data-demo-stage]");
  if (!stage) return;
  document.querySelectorAll("[data-demo]").forEach((button) => button.addEventListener("click", () => {
    const next = button.dataset.demo;
    stage.dataset.state = next;
    document.querySelectorAll("[data-demo]").forEach((item) => item.setAttribute("aria-selected", String(item === button)));
    document.querySelectorAll("[data-demo-panel]").forEach((panel) => {
      const active = panel.dataset.demoPanel === next;
      panel.hidden = !active;
      panel.classList.toggle("is-active", active);
    });
  }));
}

function bindLandingMotion() {
  const items = [...document.querySelectorAll(".landing-shell .reveal")];
  if (!items.length) return;
  document.documentElement.classList.add("motion-ready");
  const observer = new IntersectionObserver((entries) => {
    entries.forEach((entry) => {
      if (!entry.isIntersecting) return;
      entry.target.classList.add("is-visible");
      observer.unobserve(entry.target);
    });
  }, { threshold: 0.12, rootMargin: "0px 0px -8%" });
  items.forEach((item) => observer.observe(item));
}

async function activateProCode(form) {
  const username = String(form.get("username") || "").trim();
  const code = String(form.get("code") || "").trim();
  if (!username || !code) return toast("Enter your username and Pro key.", true);
  try {
    const response = await fetch("/api/license/redeem", { method: "POST", headers: { "content-type": "application/json", "x-glint-device": deviceId }, body: JSON.stringify({ username, code }) });
    const result = await response.json();
    if (!response.ok || !result.active) throw new Error(result.error || "That Pro code could not be activated.");
    if (billing) billing.current = "pro";
    proProfile = result;
    await loadBilling();
    toast("Glint Pro is active on this device.");
  } catch (error) {
    toast(error.message || "That Pro code could not be activated.", true);
  }
}

async function loadBilling() {
  try {
    const response = await fetch("/api/glint/status", { headers: { accept: "application/json" } });
    if (!response.ok) return;
    billing = (await response.json()).plan || null;
    const licenseStatus = await fetch("/api/license/status", { headers: { accept: "application/json", "x-glint-device": deviceId } });
    const entitlement = licenseStatus.ok ? await licenseStatus.json() : null;
    proProfile = entitlement;
    if (entitlement?.active && billing) billing.current = "pro";
    const usageResponse = await fetch("/api/usage", { headers: { accept: "application/json", "x-glint-device": deviceId } });
    if (usageResponse.ok) usage = await usageResponse.json();
    if (["/", "/app", "/pro"].includes(location.pathname)) render();
  } catch {
    // The landing page remains usable while the local server starts.
  }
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
  bindPage();
  render();
  if (shouldShowOnboarding()) {
    window.requestAnimationFrame(() => {
      const step = currentOnboardingStep();
      if (step) startStep(step);
    });
  }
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
  state.lessonId ||= crypto.randomUUID().replaceAll("-", "");

  // Preserve the most recent exchange before appending the new learner turn.
  // The server uses this pair to continue the current step instead of treating
  // every invocation as a brand-new question.
  const previousAssistantIndex = state.messages.findLastIndex((message) => message.role === "assistant");
  const previousAssistant = previousAssistantIndex >= 0 ? state.messages[previousAssistantIndex] : null;
  const previousPerson = previousAssistantIndex >= 0
    ? state.messages.slice(0, previousAssistantIndex).findLast((message) => message.role === "person")
    : null;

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
      headers: {
        "content-type": "application/json",
        "x-glint-device": deviceId,
        "x-glint-lesson": state.lessonId,
      },
      body: JSON.stringify({
        question,
        image,
        previousQuestion: previousPerson?.text,
        previousAnswer: previousAssistant?.text,
      }),
    });
    const result = await response.json().catch(() => ({}));
    if (result.usage) usage = result.usage;
    if (!response.ok && result.resetAt) {
      const reset = new Intl.DateTimeFormat(undefined, { hour: "numeric", minute: "2-digit", day: "numeric", month: "short" }).format(new Date(result.resetAt));
      throw new Error(`${result.error} You can start another lesson at ${reset}.`);
    }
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
loadBilling();
