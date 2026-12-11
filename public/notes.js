const app = document.querySelector("#app");
const toastRegion = document.querySelector("#toast-region");

const state = {
  tab: "notes",
  status: null,
  notes: [],
  recordings: [],
  sessions: [],
  activeNote: null,
  activeRecording: null,
  activeSession: null,
  quiz: null,
  quizResult: null,
  recording: null,
  recordingStartedAt: 0,
  busy: "",
};

const tabs = [
  ["notes", "Notes"],
  ["draw", "Draw & diagram"],
  ["record", "Record class"],
  ["tutor", "Tutor"],
  ["history", "Lesson history"],
  ["quiz", "Quiz"],
  ["plan", "Plan & usage"],
];

function escapeHtml(value = "") {
  return String(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#039;");
}

function toast(message, error = false) {
  toastRegion.innerHTML = `<div class="toast${error ? " error" : ""}">${escapeHtml(message)}</div>`;
  setTimeout(() => (toastRegion.innerHTML = ""), 4200);
}

async function api(path, options = {}) {
  const response = await fetch(path, options);
  const body = response.headers.get("content-type")?.includes("application/json") ? await response.json() : await response.text();
  if (!response.ok) throw new Error(body?.error || `Request failed (${response.status}).`);
  return body;
}

async function busy(label, action) {
  state.busy = label;
  render();
  try {
    return await action();
  } catch (error) {
    toast(error.message || "Something went wrong.", true);
    return null;
  } finally {
    state.busy = "";
    render();
  }
}

function noteText(note) {
  return (note?.blocks || [])
    .filter((block) => block.type === "heading" || block.type === "text")
    .map((block) => (block.type === "heading" ? `# ${block.text}` : block.text))
    .join("\n\n");
}

function textBlocks(text, existing = []) {
  const linked = existing.filter((block) => !["heading", "text"].includes(block.type));
  const blocks = text
    .split(/\n{2,}/)
    .map((part) => part.trim())
    .filter(Boolean)
    .map((part) =>
      part.startsWith("# ")
        ? { id: `block-${crypto.randomUUID()}`, type: "heading", text: part.slice(2).trim() }
        : { id: `block-${crypto.randomUUID()}`, type: "text", text: part },
    );
  return [...blocks, ...linked];
}

async function refresh() {
  const [status, notes, recordings, sessions] = await Promise.all([
    api("/api/glint/status"),
    api("/api/notes"),
    api("/api/recordings"),
    api("/api/tutor"),
  ]);
  state.status = status;
  state.notes = notes.notes;
  state.recordings = recordings.recordings;
  state.sessions = sessions.sessions;
}

function shell(content) {
  const selected = state.activeNote?.id;
  const planName = state.status?.plan?.current === "pro" ? "Pro" : "Free";
  return `<header class="notes-header">
    <a class="brand" href="/"><span class="brand-mark" aria-hidden="true"></span><span>Glint</span></a>
    <div class="product-name"><span>Notes</span><small>Local study workspace</small></div>
    <nav aria-label="Primary"><a href="/app">Screen tutor</a><a href="/notes" aria-current="page">Notes</a></nav>
    <div class="header-meta">${state.status ? `<span class="plan-badge">${planName}</span><span class="sync-state"><i></i>Saved on this Mac</span>` : "Opening workspace…"}</div>
  </header>
  <div class="notes-shell">
    <aside class="sidebar">
      <div class="sidebar-label">Workspace</div>
      <div class="tablist" role="tablist" aria-label="Glint Notes">
        ${tabs.map(([id, label], index) => `<button role="tab" data-tab="${id}" aria-selected="${state.tab === id}"><span class="nav-glyph" aria-hidden="true">${["N", "D", "R", "T", "H", "Q", "P"][index]}</span><span>${label}</span></button>`).join("")}
      </div>
      <section class="side-section"><div class="side-heading"><h2>Documents</h2><button class="icon-button" data-new-note aria-label="Create a new document">+</button></div>
        ${state.notes.length > 4 ? '<label class="search-field"><span class="sr-only">Search documents</span><input id="note-search" type="search" placeholder="Search notes"></label>' : ""}
        ${state.notes.length ? `<ul class="side-list">${state.notes.map((note) => `<li><button data-open-note="${note.id}" aria-current="${selected === note.id}">${escapeHtml(note.title)}</button></li>`).join("")}</ul>` : '<p class="side-empty">No notes yet.</p>'}
      </section>
    </aside>
    <main id="main" class="panel">${content}</main>
  </div>`;
}

function notePanel() {
  const note = state.activeNote;
  if (!note) return `<section class="library-hero"><div><p class="eyebrow">Your study desk</p><h1>Everything you learned,<br>ready to teach you back.</h1><p class="lede">Record a class, turn it into clear notes, then learn through guided follow-ups.</p></div><div class="quick-actions"><button class="button" data-tab="record"><span aria-hidden="true">●</span> Record class</button><button class="button primary" data-new-note>New note <span aria-hidden="true">＋</span></button></div></section>
    <section class="library-stats" aria-label="Workspace summary"><div><strong>${state.notes.length}</strong><span>Documents</span></div><div><strong>${state.recordings.length}</strong><span>Classes captured</span></div><div><strong>${state.sessions.length}</strong><span>Guided lessons</span></div><div><strong>${state.sessions.reduce((sum, item) => sum + item.concepts.length, 0)}</strong><span>Concepts covered</span></div></section>
    <div class="section-heading"><div><p class="eyebrow">Library</p><h2>Recent documents</h2></div>${state.notes.length ? '<span class="local-note">Private · stored locally</span>' : ""}</div>
    ${state.notes.length ? `<div class="note-list">${state.notes.map((item, index) => {
      const preview = noteText(item).replace(/^#\s+/gm, "").trim();
      return `<button data-open-note="${item.id}"><span class="document-icon" aria-hidden="true">${String(index + 1).padStart(2, "0")}</span><span class="note-identity"><strong>${escapeHtml(item.title)}</strong><small>${escapeHtml(item.topic || "Unsorted")}</small></span><span class="note-list-preview">${escapeHtml(preview.slice(0, 130) || "Empty note")}</span><time>${new Date(item.updatedAt).toLocaleDateString(undefined, { month: "short", day: "numeric" })}</time><span class="row-arrow" aria-hidden="true">→</span></button>`;
    }).join("")}</div>` : `<div class="empty-state"><div class="empty-mark" aria-hidden="true"></div><h2>No notes yet</h2><p>Record a class to generate structured notes, or start with a blank page.</p></div>`}`;
  const linked = note.blocks.filter((block) => ["diagram", "canvas", "recording"].includes(block.type));
  const words = noteText(note).trim().split(/\s+/).filter(Boolean).length;
  return `<div class="document-topbar"><button class="back-to-library" data-close-note>← Library</button><span id="save-status" class="save-state" role="status"><i></i>Saved locally</span><button class="button small" data-tab="tutor">Study this note</button></div>
    <article class="document-sheet"><div class="document-heading"><p class="eyebrow">Study document</p><input id="note-title" class="title-input" aria-label="Document title" type="text" value="${escapeHtml(note.title)}"><input id="note-topic" class="topic-input" aria-label="Document topic" type="text" value="${escapeHtml(note.topic)}" placeholder="Add a subject or topic"></div>
    <label class="field note-editor"><span class="sr-only">Notes</span><textarea id="note-body" placeholder="# Start with a clear heading\n\nCapture the idea in your own words…">${escapeHtml(noteText(note))}</textarea><span class="editor-meta">${words} words · autosaves to your Glint folder</span></label>
    ${linked.length ? `<div class="chips">${linked.map((block) => `<span class="chip">${escapeHtml(block.type)}</span>`).join("")}</div>` : ""}
    </article>`;
}

function drawPanel() {
  return `<p class="eyebrow">Visual notes</p><h1>Draw or generate a diagram</h1><p class="lede">Sketch freely, or describe the visual you need. Saved visuals stay in the local Glint workspace.</p>
    <div class="toolbar"><button class="swatch" data-color="#4354c5" aria-label="Blue pen" aria-pressed="true" style="background:#4354c5"></button><button class="swatch" data-color="#151826" aria-label="Black pen" aria-pressed="false" style="background:#151826"></button><button class="swatch" data-color="#d9475c" aria-label="Red pen" aria-pressed="false" style="background:#d9475c"></button><button class="button small" data-clear-canvas>Clear</button><span class="spacer"></span><button class="button primary" data-save-canvas ${state.busy ? "disabled" : ""}>Save drawing</button></div>
    <div class="canvas-stage"><canvas id="drawing" width="1200" height="700" aria-label="Drawing canvas"></canvas></div>
    <h2>AI diagram</h2><div class="row"><label class="field" style="flex:1">Describe the diagram<input id="diagram-prompt" type="text" placeholder="How photosynthesis moves energy through a plant"></label><button class="button primary" data-create-diagram ${state.busy ? "disabled" : ""}>Generate</button></div>
    <div id="diagram-output"></div>`;
}

function recordingCard(recording) {
  const status = recording.transcript?.status || "pending";
  return `<article class="card"><div class="toolbar"><strong>${escapeHtml(recording.title)}</strong><span class="badge ${status}">${status}</span></div>
    <audio controls preload="metadata" src="/api/recordings/${recording.id}/audio"></audio>
    <div class="toolbar" style="margin-top:var(--space-3)"><button class="button small" data-transcribe="${recording.id}" ${state.busy ? "disabled" : ""}>Transcribe</button><button class="button small primary" data-distill="${recording.id}" ${status !== "ready" || state.busy ? "disabled" : ""}>Create notes</button></div>
    ${recording.transcript?.error ? `<p class="inline-error">${escapeHtml(recording.transcript.error)}</p>` : ""}
    ${recording.transcript?.segments?.length ? `<ol class="segments">${recording.transcript.segments.slice(0, 80).map((segment) => `<li><span>${Math.floor(segment.start / 60)}:${String(Math.floor(segment.start % 60)).padStart(2, "0")}</span><span>${escapeHtml(segment.text)}</span></li>`).join("")}</ol>` : ""}
  </article>`;
}

function recordPanel() {
  return `<p class="eyebrow">Class capture</p><h1>Record a class</h1><p class="lede">Record from your microphone or import an audio file. Glint transcribes it and creates a local study document.</p>
    <div class="recorder${state.recording ? " live" : ""}"><span class="rec-dot"></span><div><strong>${state.recording ? "Recording class" : "Ready to listen"}</strong><p>${state.recording ? '<span id="recording-time">00:00</span> · notes will be created when you stop' : "Glint only listens after you press record."}</p></div><span class="spacer"></span><button class="button ${state.recording ? "danger" : "primary"}" data-record>${state.recording ? "Stop & create notes" : "Start recording"}</button><label class="button">Import audio<input id="audio-file" type="file" accept="audio/*" hidden></label></div>
    <h2>Recordings</h2>${state.recordings.length ? state.recordings.map(recordingCard).join("") : '<p class="side-empty">No class recordings yet.</p>'}`;
}

function tutorPanel() {
  const session = state.activeSession;
  if (!session) return `<p class="eyebrow">AI tutor</p><h1>Learn from your notes</h1><p class="lede">Choose a document and Glint will teach it step by step. Only concepts actually taught are eligible for the quiz.</p>
    <label class="field">Study document<select id="tutor-note"><option value="">Choose a note</option>${state.notes.map((note) => `<option value="${note.id}" ${state.activeNote?.id === note.id ? "selected" : ""}>${escapeHtml(note.title)}</option>`).join("")}</select></label>
    <button class="button primary" data-start-tutor style="margin-top:var(--space-3)" ${state.busy ? "disabled" : ""}>Start tutoring</button>`;
  return `<p class="eyebrow">AI tutor · ${escapeHtml(session.topic)}</p><h1>Study session</h1><div class="chips">${session.concepts.map((concept) => `<span class="chip">${escapeHtml(concept)}</span>`).join("")}</div>
    <div class="chat">${session.turns.map((turn) => `<article class="bubble ${turn.role}">${turn.concept ? `<span class="concept">${escapeHtml(turn.concept)}</span>` : ""}${escapeHtml(turn.text)}${turn.visual?.type === "diagram" ? `<img src="/api/diagrams/${turn.visual.refId}/svg" alt="Diagram created by the tutor">` : ""}</article>`).join("")}</div>
    <form class="composer" id="tutor-form"><input id="tutor-message" type="text" placeholder="Ask a question or say ‘teach me the next idea’" autocomplete="off"><button class="button primary" ${state.busy ? "disabled" : ""}>Send</button></form>
    <button class="button" data-go-quiz ${session.concepts.length ? "" : "disabled"}>Quiz me on what you taught</button>`;
}

function historyPanel() {
  if (!state.sessions.length) return `<p class="eyebrow">Lesson history</p><h1>Your past lessons</h1><p class="lede">Tutor sessions will appear here automatically after you start learning.</p>`;
  return `<p class="eyebrow">Lesson history</p><h1>Your past lessons</h1><p class="lede">Every lesson is stored locally and can be continued at any time.</p><div class="card-grid">${state.sessions.map((session) => `<article class="card"><div class="toolbar"><div><strong>${escapeHtml(session.topic)}</strong><p>${new Date(session.updatedAt).toLocaleString()}</p></div><span class="badge ready">${session.turns.length} messages</span></div><p>${escapeHtml(session.concepts.join(", ") || "Lesson started")}</p><button class="button primary" data-open-session="${session.id}">Continue lesson</button></article>`).join("")}</div>`;
}

function quizPanel() {
  if (!state.activeSession) return `<p class="eyebrow">Knowledge check</p><h1>No lesson yet</h1><p class="lede">Start a Tutor session first. Glint restricts quizzes to concepts covered in that lesson.</p><button class="button primary" data-tab="tutor">Open Tutor</button>`;
  if (!state.quiz) return `<p class="eyebrow">Knowledge check</p><h1>Quiz: ${escapeHtml(state.activeSession.topic)}</h1><p class="lede">This quiz will use only: ${escapeHtml(state.activeSession.concepts.join(", ") || "concepts taught in the session")}.</p><button class="button primary" data-create-quiz ${state.busy || !state.activeSession.concepts.length ? "disabled" : ""}>Generate quiz</button>`;
  return `<p class="eyebrow">Knowledge check</p><h1>${escapeHtml(state.quiz.topic)}</h1><form id="quiz-form">${state.quiz.questions.map((question, index) => `<section class="question"><p class="concept">${escapeHtml(question.concept)}</p><fieldset><legend>${index + 1}. ${escapeHtml(question.prompt)}</legend>${question.kind === "mcq" ? `<div class="options">${question.options.map((option) => `<label><input type="radio" name="${question.id}" value="${escapeHtml(option)}"><span>${escapeHtml(option)}</span></label>`).join("")}</div>` : `<input type="text" name="${question.id}" placeholder="Your answer">`}</fieldset>${state.quizResult ? feedbackFor(question.id) : ""}</section>`).join("")}<button class="button primary" ${state.quizResult || state.busy ? "disabled" : ""}>Check answers</button></form>${state.quizResult ? `<h2>Score: ${state.quizResult.attempt.correct}/${state.quizResult.attempt.total}</h2><button class="button" data-new-quiz>Try another quiz</button>` : ""}`;
}

function planPanel() {
  const billing = state.status?.plan;
  if (!billing) return `<p class="eyebrow">Membership</p><h1>Loading plans…</h1>`;
  const current = billing.current;
  const cards = billing.plans.map((plan) => {
    const isCurrent = plan.id === current;
    const limits = plan.limits;
    return `<article class="plan-card${plan.id === "pro" ? " featured" : ""}">
      <div class="toolbar"><div><p class="eyebrow">${plan.id === "pro" ? "More room to learn" : "Start here"}</p><h2>${escapeHtml(plan.name)}</h2></div>${isCurrent ? '<span class="badge ready">Current plan</span>' : ""}</div>
      <p class="plan-price">${plan.priceInrMonthly ? `₹${plan.priceInrMonthly.toLocaleString("en-IN")}<span>/month</span>` : `₹0<span>/month</span>`}</p>
      <ul class="plan-limits">
        <li><strong>${limits.screenQuestions.toLocaleString("en-IN")}</strong> screen questions / month</li>
        <li><strong>${limits.classRecordings.toLocaleString("en-IN")}</strong> class recordings / month</li>
        <li><strong>${limits.tutorMessages.toLocaleString("en-IN")}</strong> tutor messages / month</li>
        <li><strong>${limits.quizzes.toLocaleString("en-IN")}</strong> generated quizzes / month</li>
      </ul>
      ${plan.id === "pro" && !isCurrent ? `<button class="button primary" data-upgrade-pro>Upgrade to Pro</button>` : ""}
    </article>`;
  }).join("");
  return `<p class="eyebrow">Membership</p><h1>Choose how much you want to learn</h1><p class="lede">Pro is ₹2,000 per month and gives you substantially more Glint, recording, tutoring, and quiz usage.</p><div class="plan-grid">${cards}</div><p class="plan-footnote">Your notes, recordings, and drawings remain stored locally on every plan.</p>`;
}

function feedbackFor(questionId) {
  const item = state.quizResult.feedback.find((entry) => entry.questionId === questionId);
  if (!item) return "";
  return `<p class="verdict ${item.correct ? "ok" : "no"}">${item.correct ? "Correct" : "Not yet"}</p><p class="feedback">${escapeHtml(item.feedback)}</p>`;
}

function render() {
  const panels = { notes: notePanel, draw: drawPanel, record: recordPanel, tutor: tutorPanel, history: historyPanel, quiz: quizPanel, plan: planPanel };
  app.innerHTML = shell(panels[state.tab]());
  bindCommon();
  if (state.tab === "draw") bindCanvas();
  if (state.recording) updateRecordingClock();
}

function bindCommon() {
  document.querySelectorAll("[data-tab]").forEach((button) => button.addEventListener("click", () => { state.tab = button.dataset.tab; render(); }));
  document.querySelectorAll("[data-open-note]").forEach((button) => button.addEventListener("click", () => openNote(button.dataset.openNote)));
  document.querySelectorAll("[data-open-session]").forEach((button) => button.addEventListener("click", () => openSession(button.dataset.openSession)));
  document.querySelectorAll("[data-new-note]").forEach((button) => button.addEventListener("click", createNote));
  document.querySelector("[data-close-note]")?.addEventListener("click", () => { state.activeNote = null; render(); });
  document.querySelector("#note-search")?.addEventListener("input", (event) => {
    const query = event.target.value.trim().toLowerCase();
    document.querySelectorAll(".side-list li").forEach((item) => { item.hidden = !item.textContent.toLowerCase().includes(query); });
  });
  ["#note-title", "#note-topic", "#note-body"].forEach((selector) => document.querySelector(selector)?.addEventListener("input", queueNoteSave));
  document.querySelector("[data-create-diagram]")?.addEventListener("click", createDiagram);
  document.querySelector("[data-record]")?.addEventListener("click", toggleRecording);
  document.querySelector("#audio-file")?.addEventListener("change", (event) => uploadRecording(event.target.files[0]));
  document.querySelectorAll("[data-transcribe]").forEach((button) => button.addEventListener("click", () => transcribe(button.dataset.transcribe)));
  document.querySelector("[data-upgrade-pro]")?.addEventListener("click", upgradeToPro);
  document.querySelectorAll("[data-distill]").forEach((button) => button.addEventListener("click", () => distill(button.dataset.distill)));
  document.querySelector("[data-start-tutor]")?.addEventListener("click", startTutor);
  document.querySelector("#tutor-form")?.addEventListener("submit", tutorMessage);
  document.querySelector("[data-go-quiz]")?.addEventListener("click", () => { state.tab = "quiz"; state.quiz = null; state.quizResult = null; render(); });
  document.querySelector("[data-create-quiz]")?.addEventListener("click", createQuiz);
  document.querySelector("#quiz-form")?.addEventListener("submit", gradeQuiz);
  document.querySelector("[data-new-quiz]")?.addEventListener("click", () => { state.quiz = null; state.quizResult = null; render(); });
}

function updateRecordingClock() {
  const output = document.querySelector("#recording-time");
  if (!output || !state.recording) return;
  const seconds = Math.floor((Date.now() - state.recordingStartedAt) / 1000);
  output.textContent = `${String(Math.floor(seconds / 60)).padStart(2, "0")}:${String(seconds % 60).padStart(2, "0")}`;
  setTimeout(updateRecordingClock, 1000);
}

async function createNote() {
  const note = await busy("Creating note", () => api("/api/notes", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ title: "Untitled class note", topic: "", blocks: [] }) }));
  if (!note) return;
  await refresh();
  state.activeNote = note;
  state.tab = "notes";
  render();
}

async function openNote(id) {
  state.activeNote = await api(`/api/notes/${id}`);
  state.tab = "notes";
  render();
}

async function openSession(id) {
  state.activeSession = await api(`/api/tutor/${id}`);
  state.tab = "tutor";
  render();
}

let noteSaveTimer;
function queueNoteSave() {
  const draft = {
    id: state.activeNote.id,
    title: document.querySelector("#note-title").value.trim(),
    topic: document.querySelector("#note-topic").value.trim(),
    text: document.querySelector("#note-body").value,
    blocks: state.activeNote.blocks,
  };
  const status = document.querySelector("#save-status");
  if (status) status.textContent = draft.title ? "Saving…" : "Add a title to save";
  clearTimeout(noteSaveTimer);
  if (!draft.title) return;
  noteSaveTimer = setTimeout(() => saveNote(draft), 650);
}

async function saveNote(draft) {
  try {
    const note = await api(`/api/notes/${draft.id}`, { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ title: draft.title, topic: draft.topic, blocks: textBlocks(draft.text, draft.blocks) }) });
    const index = state.notes.findIndex((item) => item.id === note.id);
    if (index >= 0) state.notes[index] = note;
    if (state.activeNote?.id === note.id) state.activeNote = note;
    const status = document.querySelector("#save-status");
    if (status) status.textContent = "Saved automatically";
  } catch (error) {
    const status = document.querySelector("#save-status");
    if (status) status.textContent = "Could not save";
    toast(error.message || "Could not save this document.", true);
  }
}

let canvasState = { color: "#4354c5", strokes: [], drawing: null };
function bindCanvas() {
  const canvas = document.querySelector("#drawing");
  const ctx = canvas.getContext("2d");
  const draw = () => {
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    ctx.lineCap = "round"; ctx.lineJoin = "round";
    for (const stroke of canvasState.strokes) {
      ctx.strokeStyle = stroke.color; ctx.lineWidth = stroke.width; ctx.beginPath();
      stroke.points.forEach((point, index) => index ? ctx.lineTo(point.x * canvas.width, point.y * canvas.height) : ctx.moveTo(point.x * canvas.width, point.y * canvas.height));
      ctx.stroke();
    }
  };
  const point = (event) => { const rect = canvas.getBoundingClientRect(); return { x: (event.clientX - rect.left) / rect.width, y: (event.clientY - rect.top) / rect.height, t: Date.now() }; };
  canvas.addEventListener("pointerdown", (event) => { canvas.setPointerCapture(event.pointerId); canvasState.drawing = { id: `stroke-${crypto.randomUUID()}`, color: canvasState.color, width: 5, audioMs: null, points: [point(event)] }; canvasState.strokes.push(canvasState.drawing); });
  canvas.addEventListener("pointermove", (event) => { if (!canvasState.drawing) return; canvasState.drawing.points.push(point(event)); draw(); });
  canvas.addEventListener("pointerup", () => (canvasState.drawing = null));
  document.querySelectorAll("[data-color]").forEach((button) => button.addEventListener("click", () => { canvasState.color = button.dataset.color; document.querySelectorAll("[data-color]").forEach((item) => item.setAttribute("aria-pressed", String(item === button))); }));
  document.querySelector("[data-clear-canvas]").addEventListener("click", () => { canvasState.strokes = []; draw(); });
  document.querySelector("[data-save-canvas]").addEventListener("click", saveCanvas);
  draw();
}

async function saveCanvas() {
  if (!canvasState.strokes.length) return toast("Draw something before saving.", true);
  const created = await busy("Saving drawing", () => api("/api/canvases", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ title: state.activeNote ? `${state.activeNote.title} drawing` : "Class drawing", noteId: state.activeNote?.id || null, width: 1200, height: 700 }) }));
  if (!created) return;
  await api(`/api/canvases/${created.id}`, { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ strokes: canvasState.strokes }) });
  if (state.activeNote) await attachBlock({ id: `block-${crypto.randomUUID()}`, type: "canvas", canvasId: created.id });
  toast("Drawing saved locally.");
}

async function attachBlock(block) {
  state.activeNote.blocks.push(block);
  state.activeNote = await api(`/api/notes/${state.activeNote.id}`, { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ blocks: state.activeNote.blocks }) });
  await refresh();
}

async function createDiagram() {
  const prompt = document.querySelector("#diagram-prompt").value.trim();
  if (!prompt) return toast("Describe the diagram first.", true);
  const result = await busy("Generating diagram", () => api("/api/diagram", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ prompt, noteId: state.activeNote?.id || null }) }));
  if (!result) return;
  if (state.activeNote) await attachBlock({ id: `block-${crypto.randomUUID()}`, type: "diagram", diagramId: result.diagram.id });
  state.tab = "draw"; render();
  document.querySelector("#diagram-output").innerHTML = `<div class="diagram-preview"><img src="${result.svgUrl}" alt="${escapeHtml(result.diagram.title)}"></div>`;
}

async function toggleRecording() {
  if (state.recording) {
    state.recording.stop();
    return;
  }
  if (!navigator.mediaDevices?.getUserMedia || !window.MediaRecorder) return toast("This browser cannot record audio. Import an audio file instead.", true);
  try {
    const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
    const chunks = [];
    const recorder = new MediaRecorder(stream);
    recorder.addEventListener("dataavailable", (event) => event.data.size && chunks.push(event.data));
    recorder.addEventListener("stop", async () => { stream.getTracks().forEach((track) => track.stop()); const blob = new Blob(chunks, { type: recorder.mimeType || "audio/webm" }); state.recording = null; await uploadRecording(new File([blob], `class-${Date.now()}.webm`, { type: blob.type }), Date.now() - state.recordingStartedAt); });
    state.recording = recorder; state.recordingStartedAt = Date.now(); recorder.start(); render();
  } catch (error) { toast(error.message || "Microphone access was denied.", true); }
}

async function uploadRecording(file, durationMs = 0) {
  if (!file) return;
  const recording = await busy("Saving recording", () => api("/api/recordings", { method: "POST", headers: { "x-glint-mime": file.type || "application/octet-stream", "x-glint-title": file.name.replace(/\.[^.]+$/, ""), "x-glint-duration-ms": String(durationMs), ...(state.activeNote ? { "x-glint-note-id": state.activeNote.id } : {}) }, body: file }));
  if (!recording) return;
  state.activeRecording = recording;
  await refresh();
  await createNotesFromRecording(recording);
}

async function createNotesFromRecording(recording) {
  const result = await busy("Turning the class into notes", async () => {
    if (recording.transcript?.status !== "ready") {
      await api(`/api/recordings/${recording.id}/transcribe`, { method: "POST" });
    }
    return api(`/api/recordings/${recording.id}/distill`, { method: "POST" });
  });
  await refresh();
  if (!result) {
    state.tab = "record";
    render();
    return;
  }
  state.activeRecording = result.recording;
  state.activeNote = result.note;
  state.tab = "notes";
  render();
  toast("Class notes created automatically and saved locally.");
}

function upgradeToPro() {
  const checkoutUrl = state.status?.plan?.checkoutUrl;
  if (!checkoutUrl) {
    toast("Pro checkout is not connected yet. Add GLINT_PRO_CHECKOUT_URL to enable upgrades.", true);
    return;
  }
  window.open(checkoutUrl, "_blank", "noopener,noreferrer");
}

async function transcribe(id) {
  const recording = await busy("Transcribing class", () => api(`/api/recordings/${id}/transcribe`, { method: "POST" }));
  if (recording) { await refresh(); toast("Transcript ready."); }
}

async function distill(id) {
  const result = await busy("Creating class notes", () => api(`/api/recordings/${id}/distill`, { method: "POST" }));
  if (!result) return;
  await refresh(); state.activeNote = result.note; state.tab = "notes"; render(); toast("Class notes created locally.");
}

async function startTutor() {
  const noteId = document.querySelector("#tutor-note").value;
  if (!noteId) return toast("Choose a study document first.", true);
  const session = await busy("Starting tutor", () => api("/api/tutor", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ noteIds: [noteId] }) }));
  if (session) { state.activeSession = session; await refresh(); render(); }
}

async function tutorMessage(event) {
  event.preventDefault();
  const input = document.querySelector("#tutor-message");
  const text = input.value.trim();
  if (!text) return;
  const result = await busy("Tutor is thinking", () => api(`/api/tutor/${state.activeSession.id}/message`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ text }) }));
  if (result) { state.activeSession = result.session; render(); }
}

async function createQuiz() {
  const quiz = await busy("Writing quiz", () => api("/api/quiz", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ sessionId: state.activeSession.id, count: 6 }) }));
  if (quiz) { state.quiz = quiz; state.quizResult = null; render(); }
}

async function gradeQuiz(event) {
  event.preventDefault();
  const form = new FormData(event.currentTarget);
  const answers = state.quiz.questions.map((question) => ({ questionId: question.id, response: String(form.get(question.id) || "") }));
  const result = await busy("Checking answers", () => api(`/api/quiz/${state.quiz.id}/grade`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ answers }) }));
  if (result) { state.quizResult = result; render(); }
}

busy("Loading", async () => { await refresh(); return true; });
