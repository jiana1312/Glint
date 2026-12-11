import { randomUUID } from "node:crypto";
import { mkdir, readFile, readdir, rename, rm, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { z } from "zod";

const root = fileURLToPath(new URL("../", import.meta.url));

// The workspace is local-first: everything a learner creates lives under one
// `glint/` directory next to the project. GLINT_DIR overrides it so tests can
// point at a scratch directory instead of the real workspace.
export function workspaceRoot(): string {
  const override = process.env.GLINT_DIR?.trim();
  if (override) return override.startsWith("/") ? override : join(root, override);
  return join(root, "glint");
}

const idPattern = /^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/;
const Id = z.string().regex(idPattern);
const Timestamp = z.number().int().nonnegative();

// Normalized canvas coordinates: (0,0) top-left, (1,1) bottom-right. `t` is
// milliseconds on the linked recording timeline (or since the stroke began
// when the canvas has no audio), which is what lets a drawing replay in sync
// with a lecture recording.
const Point = z.object({
  x: z.number().min(0).max(1),
  y: z.number().min(0).max(1),
  t: z.number().int().nonnegative(),
});

export const Stroke = z.object({
  id: Id,
  color: z.string().min(1).max(32),
  width: z.number().min(0.5).max(40),
  audioMs: z.number().int().nonnegative().nullable().default(null),
  points: z.array(Point).min(1).max(5000),
});

export const Canvas = z.object({
  id: Id,
  noteId: Id.nullable().default(null),
  title: z.string().min(1).max(160),
  createdAt: Timestamp,
  updatedAt: Timestamp,
  width: z.number().int().positive().max(20000),
  height: z.number().int().positive().max(20000),
  // Anchor that puts the stroke timeline on the recording timeline.
  audio: z
    .object({ recordingId: Id, offsetMs: z.number().int().nonnegative() })
    .nullable()
    .default(null),
  strokes: z.array(Stroke).max(2000),
});

const BlockBase = { id: Id };
const Block = z.discriminatedUnion("type", [
  z.object({ ...BlockBase, type: z.literal("heading"), text: z.string().max(400) }),
  z.object({ ...BlockBase, type: z.literal("text"), text: z.string().max(40000) }),
  z.object({ ...BlockBase, type: z.literal("canvas"), canvasId: Id }),
  z.object({ ...BlockBase, type: z.literal("diagram"), diagramId: Id }),
  z.object({ ...BlockBase, type: z.literal("recording"), recordingId: Id }),
]);

export const Note = z.object({
  id: Id,
  title: z.string().min(1).max(200),
  topic: z.string().max(160).default(""),
  createdAt: Timestamp,
  updatedAt: Timestamp,
  blocks: z.array(Block).max(500),
  // Where the note came from: written by hand, distilled from a recording, or
  // produced while teaching in Tutor Mode.
  source: z
    .object({ type: z.enum(["manual", "recording", "tutor"]), refId: Id.optional() })
    .default({ type: "manual" }),
});

export const Transcript = z.object({
  status: z.enum(["pending", "ready", "failed"]),
  engine: z.string().max(80).default("whisper.cpp"),
  model: z.string().max(80).default(""),
  error: z.string().max(400).nullable().default(null),
  segments: z
    .array(
      z.object({
        start: z.number().nonnegative(),
        end: z.number().nonnegative(),
        text: z.string().max(2000),
      }),
    )
    .max(20000),
});

export const Recording = z.object({
  id: Id,
  noteId: Id.nullable().default(null),
  title: z.string().min(1).max(200),
  createdAt: Timestamp,
  durationMs: z.number().int().nonnegative().default(0),
  mime: z.string().max(120),
  file: z.string().max(200),
  bytes: z.number().int().nonnegative().default(0),
  transcript: Transcript.default({ status: "pending", engine: "whisper.cpp", model: "", error: null, segments: [] }),
  lectureNoteId: Id.nullable().default(null),
});

export const Diagram = z.object({
  id: Id,
  noteId: Id.nullable().default(null),
  title: z.string().min(1).max(200),
  prompt: z.string().min(1).max(2000),
  createdAt: Timestamp,
  svgFile: z.string().max(200),
  width: z.number().int().positive().default(800),
  height: z.number().int().positive().default(600),
});

export const SessionTurn = z.object({
  id: Id,
  role: z.enum(["tutor", "learner"]),
  text: z.string().max(8000),
  concept: z.string().max(200).default(""),
  visual: z
    .object({ type: z.enum(["diagram", "canvas"]), refId: Id })
    .nullable()
    .default(null),
  at: Timestamp,
});

export const Session = z.object({
  id: Id,
  topic: z.string().min(1).max(200),
  noteIds: z.array(Id).max(50),
  recordingIds: z.array(Id).max(50),
  startedAt: Timestamp,
  updatedAt: Timestamp,
  // Every concept the tutor has actually taught, in order. This is the
  // syllabus the quiz generator is restricted to.
  concepts: z.array(z.string().max(200)).max(300),
  turns: z.array(SessionTurn).max(400),
});

export const Question = z.object({
  id: Id,
  topic: z.string().max(200),
  concept: z.string().max(200),
  prompt: z.string().min(1).max(1200),
  kind: z.enum(["mcq", "short"]),
  options: z.array(z.string().max(300)).min(2).max(6).default([]),
  answer: z.string().min(1).max(600),
  explanation: z.string().min(1).max(1200),
  difficulty: z.enum(["easy", "medium", "hard"]).default("medium"),
});

export const Attempt = z.object({
  id: Id,
  at: Timestamp,
  answers: z.array(
    z.object({
      questionId: Id,
      response: z.string().max(2000),
      correct: z.boolean(),
      feedback: z.string().max(1200),
    }),
  ),
  correct: z.number().int().nonnegative(),
  total: z.number().int().nonnegative(),
});

export const Quiz = z.object({
  id: Id,
  sessionId: Id,
  noteIds: z.array(Id).max(50),
  topic: z.string().min(1).max(200),
  createdAt: Timestamp,
  questions: z.array(Question).min(1).max(40),
  attempts: z.array(Attempt).max(200),
});

export const Mastery = z.object({
  topics: z.record(
    z.string().max(200),
    z.object({
      topic: z.string().max(200),
      correct: z.number().int().nonnegative(),
      wrong: z.number().int().nonnegative(),
      score: z.number().min(0).max(1),
      attempts: z.number().int().nonnegative(),
      updatedAt: Timestamp,
    }),
  ),
});

export type Stroke = z.infer<typeof Stroke>;
export type Canvas = z.infer<typeof Canvas>;
export type Note = z.infer<typeof Note>;
export type Recording = z.infer<typeof Recording>;
export type Diagram = z.infer<typeof Diagram>;
export type Session = z.infer<typeof Session>;
export type SessionTurn = z.infer<typeof SessionTurn>;
export type Quiz = z.infer<typeof Quiz>;
export type Question = z.infer<typeof Question>;
export type Attempt = z.infer<typeof Attempt>;
export type Mastery = z.infer<typeof Mastery>;
export type Block = z.infer<typeof Block>;

const DIRS = ["notes", "canvases", "diagrams", "recordings", "sessions", "quizzes", "models"] as const;

export function newId(prefix: "note" | "canvas" | "diagram" | "recording" | "session" | "quiz" | "turn" | "question" | "attempt" | "stroke" | "block"): string {
  return `${prefix}-${randomUUID()}`;
}

export function now(): number {
  return Date.now();
}

function pathFor(...parts: string[]): string {
  for (const part of parts) {
    if (!idPattern.test(part) && !/^[A-Za-z0-9][A-Za-z0-9_.-]{0,120}$/.test(part)) {
      throw new Error(`Unsafe workspace path segment: ${part}`);
    }
  }
  return join(workspaceRoot(), ...parts);
}

export async function ensureWorkspace(): Promise<void> {
  await mkdir(workspaceRoot(), { recursive: true });
  await Promise.all(DIRS.map((dir) => mkdir(join(workspaceRoot(), dir), { recursive: true })));
}

async function readJson<T>(file: string, schema: z.ZodType<T>): Promise<T> {
  const raw = await readFile(file, "utf8");
  return schema.parse(JSON.parse(raw));
}

async function writeJson(file: string, value: unknown): Promise<void> {
  // Write to a temp file then rename, so a crash mid-write never leaves a
  // half-written note behind.
  const temp = `${file}.${randomUUID().slice(0, 8)}.tmp`;
  await writeFile(temp, `${JSON.stringify(value, null, 2)}\n`, "utf8");
  await rename(temp, file);
}

async function writeText(file: string, value: string): Promise<void> {
  const temp = `${file}.${randomUUID().slice(0, 8)}.tmp`;
  await writeFile(temp, value.endsWith("\n") ? value : `${value}\n`, "utf8");
  await rename(temp, file);
}

function noteMarkdown(note: Note): string {
  const body = note.blocks.flatMap((block) => {
    if (block.type === "heading") return [`## ${block.text}`];
    if (block.type === "text") return [block.text];
    if (block.type === "canvas") return [`[Drawing: ${block.canvasId}]`];
    if (block.type === "diagram") return [`[Diagram: ${block.diagramId}]`];
    if (block.type === "recording") return [`[Recording: ${block.recordingId}]`];
    return [];
  });
  return [`# ${note.title}`, note.topic ? `Topic: ${note.topic}` : "", ...body].filter(Boolean).join("\n\n");
}

function sessionMarkdown(session: Session): string {
  const turns = session.turns.map((turn) =>
    `## ${turn.role === "tutor" ? "Glint" : "Learner"}\n\n${turn.text}`,
  );
  return [`# Lesson: ${session.topic}`, `Started: ${new Date(session.startedAt).toISOString()}`, session.concepts.length ? `Concepts: ${session.concepts.join(", ")}` : "", ...turns].filter(Boolean).join("\n\n");
}

function dirOf(kind: (typeof DIRS)[number]): string {
  return join(workspaceRoot(), kind);
}

export async function listFiles(kind: (typeof DIRS)[number], extension = ".json"): Promise<string[]> {
  try {
    const entries = await readdir(dirOf(kind));
    return entries.filter((name) => name.endsWith(extension)).map((name) => name.slice(0, -extension.length)).sort();
  } catch {
    return [];
  }
}

// --- notes -----------------------------------------------------------------

export async function listNotes(): Promise<Note[]> {
  const ids = await listFiles("notes");
  const notes = await Promise.all(
    ids.map(async (id) => {
      try {
        return await readJson(pathFor("notes", `${id}.json`), Note);
      } catch {
        return null;
      }
    }),
  );
  return notes.filter((note): note is Note => note !== null).sort((a, b) => b.updatedAt - a.updatedAt);
}

export async function readNote(id: string): Promise<Note | null> {
  try {
    return await readJson(pathFor("notes", `${id}.json`), Note);
  } catch {
    return null;
  }
}

export async function writeNote(note: Note): Promise<Note> {
  const parsed = Note.parse(note);
  await ensureWorkspace();
  await Promise.all([
    writeJson(pathFor("notes", `${parsed.id}.json`), parsed),
    writeText(pathFor("notes", `${parsed.id}.md`), noteMarkdown(parsed)),
  ]);
  return parsed;
}

export async function deleteNote(id: string): Promise<boolean> {
  try {
    await Promise.all([
      rm(pathFor("notes", `${id}.json`)),
      rm(pathFor("notes", `${id}.md`), { force: true }),
    ]);
    return true;
  } catch {
    return false;
  }
}

// --- canvases --------------------------------------------------------------

export async function readCanvas(id: string): Promise<Canvas | null> {
  try {
    return await readJson(pathFor("canvases", `${id}.json`), Canvas);
  } catch {
    return null;
  }
}

export async function listCanvases(): Promise<Canvas[]> {
  const ids = await listFiles("canvases");
  const canvases = await Promise.all(
    ids.map(async (id) => {
      try {
        return await readJson(pathFor("canvases", `${id}.json`), Canvas);
      } catch {
        return null;
      }
    }),
  );
  return canvases.filter((canvas): canvas is Canvas => canvas !== null).sort((a, b) => b.updatedAt - a.updatedAt);
}

export async function writeCanvas(canvas: Canvas): Promise<Canvas> {
  const parsed = Canvas.parse(canvas);
  await ensureWorkspace();
  await writeJson(pathFor("canvases", `${parsed.id}.json`), parsed);
  return parsed;
}

export async function deleteCanvas(id: string): Promise<boolean> {
  try {
    await rm(pathFor("canvases", `${id}.json`));
    return true;
  } catch {
    return false;
  }
}

// --- recordings ------------------------------------------------------------

export function audioExtension(mime: string): string {
  if (mime.includes("webm")) return "webm";
  if (mime.includes("ogg") || mime.includes("opus")) return "ogg";
  if (mime.includes("mp4") || mime.includes("m4a")) return "m4a";
  if (mime.includes("mpeg") || mime.includes("mp3")) return "mp3";
  if (mime.includes("wav")) return "wav";
  if (mime.includes("x-aiff") || mime.includes("aiff")) return "aiff";
  return "bin";
}

export async function readRecording(id: string): Promise<Recording | null> {
  try {
    return await readJson(pathFor("recordings", `${id}.json`), Recording);
  } catch {
    return null;
  }
}

export async function listRecordings(): Promise<Recording[]> {
  const ids = await listFiles("recordings");
  const recordings = await Promise.all(
    ids.map(async (id) => {
      try {
        return await readJson(pathFor("recordings", `${id}.json`), Recording);
      } catch {
        return null;
      }
    }),
  );
  return recordings.filter((item): item is Recording => item !== null).sort((a, b) => b.createdAt - a.createdAt);
}

export async function writeRecording(recording: Recording): Promise<Recording> {
  const parsed = Recording.parse(recording);
  await ensureWorkspace();
  await writeJson(pathFor("recordings", `${parsed.id}.json`), parsed);
  return parsed;
}

export async function writeAudio(id: string, mime: string, bytes: Uint8Array): Promise<string> {
  await ensureWorkspace();
  const file = `${id}.${audioExtension(mime)}`;
  await writeFile(pathFor("recordings", file), bytes);
  return `recordings/${file}`;
}

export function audioPath(file: string): string {
  const name = file.split("/").pop() || file;
  return pathFor("recordings", name);
}

// --- diagrams --------------------------------------------------------------

export async function readDiagram(id: string): Promise<Diagram | null> {
  try {
    return await readJson(pathFor("diagrams", `${id}.json`), Diagram);
  } catch {
    return null;
  }
}

export async function listDiagrams(): Promise<Diagram[]> {
  const ids = await listFiles("diagrams");
  const diagrams = await Promise.all(
    ids.map(async (id) => {
      try {
        return await readJson(pathFor("diagrams", `${id}.json`), Diagram);
      } catch {
        return null;
      }
    }),
  );
  return diagrams.filter((item): item is Diagram => item !== null).sort((a, b) => b.createdAt - a.createdAt);
}

export async function writeDiagram(diagram: Diagram, svg: string): Promise<Diagram> {
  const parsed = Diagram.parse(diagram);
  await ensureWorkspace();
  await writeFile(pathFor("diagrams", `${parsed.id}.svg`), svg, "utf8");
  await writeJson(pathFor("diagrams", `${parsed.id}.json`), parsed);
  return parsed;
}

export async function readDiagramSvg(id: string): Promise<string | null> {
  try {
    return await readFile(pathFor("diagrams", `${id}.svg`), "utf8");
  } catch {
    return null;
  }
}

export async function deleteDiagram(id: string): Promise<boolean> {
  try {
    await rm(pathFor("diagrams", `${id}.json`));
    await rm(pathFor("diagrams", `${id}.svg`)).catch(() => undefined);
    return true;
  } catch {
    return false;
  }
}

// --- tutor sessions --------------------------------------------------------

export async function readSession(id: string): Promise<Session | null> {
  try {
    return await readJson(pathFor("sessions", `${id}.json`), Session);
  } catch {
    return null;
  }
}

export async function listSessions(): Promise<Session[]> {
  const ids = await listFiles("sessions");
  const sessions = await Promise.all(
    ids.map(async (id) => {
      try {
        return await readJson(pathFor("sessions", `${id}.json`), Session);
      } catch {
        return null;
      }
    }),
  );
  return sessions.filter((item): item is Session => item !== null).sort((a, b) => b.updatedAt - a.updatedAt);
}

export async function writeSession(session: Session): Promise<Session> {
  const parsed = Session.parse(session);
  await ensureWorkspace();
  await Promise.all([
    writeJson(pathFor("sessions", `${parsed.id}.json`), parsed),
    writeText(pathFor("sessions", `${parsed.id}.md`), sessionMarkdown(parsed)),
  ]);
  return parsed;
}

// --- quizzes and mastery ---------------------------------------------------

export async function readQuiz(id: string): Promise<Quiz | null> {
  try {
    return await readJson(pathFor("quizzes", `${id}.json`), Quiz);
  } catch {
    return null;
  }
}

export async function listQuizzes(): Promise<Quiz[]> {
  const ids = await listFiles("quizzes");
  const quizzes = await Promise.all(
    ids.map(async (id) => {
      try {
        return await readJson(pathFor("quizzes", `${id}.json`), Quiz);
      } catch {
        return null;
      }
    }),
  );
  return quizzes.filter((item): item is Quiz => item !== null).sort((a, b) => b.createdAt - a.createdAt);
}

export async function writeQuiz(quiz: Quiz): Promise<Quiz> {
  const parsed = Quiz.parse(quiz);
  await ensureWorkspace();
  await writeJson(pathFor("quizzes", `${parsed.id}.json`), parsed);
  return parsed;
}

export async function readMastery(): Promise<Mastery> {
  try {
    return await readJson(pathFor("mastery.json"), Mastery);
  } catch {
    return { topics: {} };
  }
}

export async function writeMastery(mastery: Mastery): Promise<Mastery> {
  const parsed = Mastery.parse(mastery);
  await ensureWorkspace();
  await writeJson(pathFor("mastery.json"), parsed);
  return parsed;
}
