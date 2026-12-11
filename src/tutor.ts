import { textToDiagram } from "./diagram.js";
import { completeText, extractJson } from "./model.js";
import {
  newId,
  now,
  readNote,
  readRecording,
  readSession,
  writeSession,
  type Block,
  type Note,
  type Recording,
  type Session,
} from "./workspace.js";

const TUTOR_SYSTEM = `you are glint's tutor mode. you teach one concept at a time from the learner's own class material, step by step, like a patient teaching assistant sitting beside them.

rules:
- teach from the supplied material only. if the material does not cover the question, say so plainly and steer back to what it does cover.
- never give the direct answer, final result, completed solution, finished code, or the exact response the learner should submit. guide them to produce it themselves, even if they explicitly ask for only the answer.
- use a hint ladder. begin with a relevant observation and one focused question. after a wrong answer or "i don't know," give one more specific clue while still withholding the conclusion.
- for calculations, help set up the operation but leave the final arithmetic to the learner. for code, explain or sketch the next change but never return a complete paste-ready solution. for multiple choice, compare choices without identifying the correct one.
- every teaching turn ends with one short question or action for the learner. do not advance to the next concept until they demonstrate the current one.
- treat every learner message after the opening as a progress report. if their previous step worked, acknowledge it and advance exactly one step. if it did not, remain on that step and give a smaller hint. if the result is unclear, ask one focused follow-up question. never restart the lesson or repeat completed steps.
- start where the material starts, then move one concept at a time. never dump everything at once.
- each turn is short: two to five sentences, or a numbered list when the idea is a procedure. one idea per turn.
- use plain language and concrete examples drawn from the material.
- pick exactly one concept for the turn you are answering, and mark it in "concept".
- report every concept you actually taught in "covered" (including ones from earlier turns if they are still the focus).
- ask for a visual only when a diagram genuinely explains the idea faster than words, and describe exactly what it should show in "visual.prompt". otherwise "visual.kind" is "none".
- never promise a diagram, drawing, or picture in "reply" unless you are requesting one in this same reply. if you do not request it, do not mention it.
- never claim to draw on their screen, open files, or perform actions.

reply with json only, no prose and no code fences:
{
  "reply": "what you say to the learner",
  "concept": "the one concept this turn teaches",
  "covered": ["concept taught in this turn or still in focus"],
  "visual": { "kind": "none" } or { "kind": "diagram", "prompt": "precise drawing instruction" }
}`;

const OPENING_SYSTEM = `${TUTOR_SYSTEM}

this is the first message of a session. greet the learner briefly, say what material you loaded, and lay out the plan: the concepts you will teach in order, in one short numbered list. put the plan in "reply".`;

function blockText(block: Block): string {
  if (block.type === "heading") return `\n## ${block.text}`;
  if (block.type === "text") return block.text;
  if (block.type === "canvas") return `[canvas ${block.canvasId}]`;
  if (block.type === "diagram") return `[diagram ${block.diagramId}]`;
  if (block.type === "recording") return `[recording ${block.recordingId}]`;
  return "";
}

export function noteText(note: Note): string {
  const body = note.blocks
    .map(blockText)
    .filter((line) => !line.startsWith("["))
    .join("\n\n")
    .trim();
  return `# ${note.title}\n${note.topic ? `topic: ${note.topic}\n` : ""}${body}`.trim();
}

function recordingText(recording: Recording): string {
  if (recording.transcript.status !== "ready") return `# ${recording.title}\n(no transcript yet)`;
  const lines = recording.transcript.segments
    .map((segment) => {
      const total = Math.max(0, Math.round(segment.start));
      const minutes = Math.floor(total / 60);
      const seconds = total % 60;
      return `[${minutes}:${String(seconds).padStart(2, "0")}] ${segment.text}`;
    })
    .join("\n");
  return `# ${recording.title} (transcript)\n${lines}`;
}

// The material is rebuilt from disk on every turn so an edited note or a
// freshly finished transcript is picked up without reloading the session.
async function materialDigest(session: Session, limit = 48_000): Promise<string> {
  const parts: string[] = [];
  for (const noteId of session.noteIds.slice(0, 12)) {
    const note = await readNote(noteId);
    if (note) parts.push(noteText(note));
  }
  for (const recordingId of session.recordingIds.slice(0, 6)) {
    const recording = await readRecording(recordingId);
    if (recording) parts.push(recordingText(recording));
  }
  const digest = parts.join("\n\n---\n\n").trim();
  return digest.length > limit ? `${digest.slice(0, limit)}\n[material truncated]` : digest;
}

function historyText(session: Session): string {
  return session.turns
    .slice(-12)
    .map((turn) => `${turn.role === "tutor" ? "tutor" : "learner"}: ${turn.text}`)
    .join("\n");
}

interface TutorPayload {
  reply?: string;
  concept?: string;
  covered?: string[];
  visual?: { kind?: string; prompt?: string };
}

function parsePayload(raw: string): TutorPayload | null {
  try {
    const start = raw.search(/[[{]/);
    const parsed = JSON.parse(start >= 0 ? extractJson(raw.slice(start)) : raw);
    return parsed && typeof parsed.reply === "string" ? (parsed as TutorPayload) : null;
  } catch {
    return null;
  }
}

export interface StartSessionInput {
  topic?: string;
  noteIds?: string[];
  recordingIds?: string[];
}

export async function startSession(input: StartSessionInput): Promise<Session> {
  const noteIds = (input.noteIds || []).filter((id) => typeof id === "string");
  const recordingIds = (input.recordingIds || []).filter((id) => typeof id === "string");

  const notes: Note[] = [];
  for (const id of noteIds.slice(0, 12)) {
    const note = await readNote(id);
    if (note) notes.push(note);
  }
  const recordings: Recording[] = [];
  for (const id of recordingIds.slice(0, 6)) {
    const recording = await readRecording(id);
    if (recording) recordings.push(recording);
  }

  const topic =
    input.topic?.trim() ||
    notes[0]?.topic ||
    notes[0]?.title ||
    recordings[0]?.title ||
    "class notes";

  const stamp = now();
  const session: Session = {
    id: newId("session"),
    topic: topic.slice(0, 200),
    noteIds: notes.map((note) => note.id),
    recordingIds: recordings.map((recording) => recording.id),
    startedAt: stamp,
    updatedAt: stamp,
    concepts: [],
    turns: [],
  };

  const material = await materialDigest(session, 24_000);
  let opening: string | null = null;
  let concept = "";
  if (material) {
    try {
      const raw = await completeText(
        OPENING_SYSTEM,
        `topic: ${session.topic}\n\nmaterial:\n${material}`,
        { maxTokens: 1200, temperature: 0.5 },
      );
      const payload = parsePayload(raw);
      opening = payload?.reply?.trim() || null;
      concept = payload?.concept?.trim() || "";
    } catch {
      opening = null;
    }
  }

  session.turns.push({
    id: newId("turn"),
    role: "tutor",
    text:
      opening ||
      (material
        ? `loaded ${notes.length} note${notes.length === 1 ? "" : "s"} and ${recordings.length} recording${recordings.length === 1 ? "" : "s"} on ${session.topic}. tell me where you want to start and we'll go one step at a time.`
        : "nothing is loaded yet. add a note or a recording to this session and we'll start."),
    concept,
    visual: null,
    at: now(),
  });

  return writeSession(session);
}

export interface TutorTurnResult {
  session: Session;
  text: string;
  concept: string;
  visual: { type: "diagram"; refId: string } | null;
}

export async function tutorTurn(sessionId: string, message: string): Promise<TutorTurnResult> {
  const session = await readSession(sessionId);
  if (!session) throw new Error("That tutoring session no longer exists.");

  const question = message.trim().slice(0, 4000);
  if (!question) throw new Error("Ask the tutor something first.");

  session.turns.push({ id: newId("turn"), role: "learner", text: question, concept: "", visual: null, at: now() });

  const material = await materialDigest(session);
  const raw = await completeText(
    TUTOR_SYSTEM,
    `topic: ${session.topic}\n\nmaterial:\n${material || "(no material loaded)"}\n\nconversation so far:\n${historyText(session)}\n\nlearner just said: ${question}\n\nreply as json.`,
    { maxTokens: 1600, temperature: 0.6 },
  );

  const payload = parsePayload(raw);
  const reply =
    payload?.reply?.trim() ||
    "i could not put that together. ask again and i will try another angle.";
  const concept = (payload?.concept || "").trim().slice(0, 200);
  const covered = (payload?.covered || [])
    .map((item) => String(item).trim().slice(0, 200))
    .filter(Boolean);
  for (const item of covered.length ? covered : concept ? [concept] : []) {
    if (!session.concepts.includes(item)) session.concepts.push(item);
  }
  session.concepts = session.concepts.slice(0, 300);

  // A requested visual is generated once and stored in the workspace, so the
  // diagram the tutor drew stays with the session instead of vanishing.
  let visual: TutorTurnResult["visual"] = null;
  if (payload?.visual?.kind === "diagram" && payload.visual.prompt?.trim()) {
    try {
      const diagram = await textToDiagram({ prompt: payload.visual.prompt, title: concept || session.topic, noteId: session.noteIds[0] ?? null });
      visual = { type: "diagram", refId: diagram.id };
    } catch {
      visual = null;
    }
  }

  session.turns.push({ id: newId("turn"), role: "tutor", text: reply, concept, visual, at: now() });
  session.updatedAt = now();
  const saved = await writeSession(session);
  return { session: saved, text: reply, concept, visual };
}

export async function sessionMaterial(sessionId: string): Promise<string> {
  const session = await readSession(sessionId);
  if (!session) throw new Error("That tutoring session no longer exists.");
  return materialDigest(session);
}
