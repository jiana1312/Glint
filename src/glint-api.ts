import type { IncomingMessage, ServerResponse } from "node:http";
import { readFile, rm } from "node:fs/promises";
import { join } from "node:path";
import { z } from "zod";
import { textToDiagram } from "./diagram.js";
import { distillRecording } from "./lecture.js";
import { provider, anthropicModel, ollamaModel } from "./model.js";
import { planStatus } from "./plans.js";
import { generateQuiz, gradeAttempt, listMastery } from "./quiz.js";
import { startSession, tutorTurn } from "./tutor.js";
import { TranscribeError, transcribeAudio, transcribeStatus } from "./transcribe.js";
import {
  audioPath,
  deleteCanvas,
  deleteDiagram,
  deleteNote,
  ensureWorkspace,
  listCanvases,
  listDiagrams,
  listNotes,
  listQuizzes,
  listRecordings,
  listSessions,
  newId,
  now,
  readCanvas,
  readDiagram,
  readDiagramSvg,
  readNote,
  readQuiz,
  readRecording,
  readSession,
  workspaceRoot,
  writeAudio,
  writeCanvas,
  writeNote,
  writeRecording,
  Canvas,
  type Note,
} from "./workspace.js";

const jsonBodyBytes = 2 * 1024 * 1024;
const audioBytes = 250 * 1024 * 1024;

function json(response: ServerResponse, status: number, body: unknown) {
  response.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "cache-control": "no-store",
    "x-content-type-options": "nosniff",
  });
  response.end(JSON.stringify(body));
}

async function readBody(request: IncomingMessage, limit: number): Promise<Buffer> {
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of request) {
    const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    size += buffer.length;
    if (size > limit) throw new Error("BODY_TOO_LARGE");
    chunks.push(buffer);
  }
  return Buffer.concat(chunks);
}

async function readJson(request: IncomingMessage): Promise<any> {
  const body = await readBody(request, jsonBodyBytes);
  try {
    return JSON.parse(body.toString("utf8"));
  } catch {
    throw new Error("INVALID_JSON");
  }
}

const errorText = (error: unknown): string => {
  if (error instanceof TranscribeError) return error.message;
  if (error instanceof Error) {
    if (error.message === "BODY_TOO_LARGE") return "That upload is too large.";
    if (error.message === "INVALID_JSON") return "The request body was not valid JSON.";
    return error.message;
  }
  return "Something went wrong.";
};

function errorStatus(error: unknown): number {
  const message = error instanceof Error ? error.message : "";
  if (message === "BODY_TOO_LARGE") return 413;
  if (message === "INVALID_JSON") return 400;
  if (message.startsWith("The model")) return 502;
  return 400;
}

const IdPath = z.string().regex(/^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/);

function segment(url: URL): string[] {
  return url.pathname.split("/").filter(Boolean);
}

function summarizeNote(note: Note) {
  return {
    id: note.id,
    title: note.title,
    topic: note.topic,
    createdAt: note.createdAt,
    updatedAt: note.updatedAt,
    source: note.source,
    blockCount: note.blocks.length,
  };
}

// Answers and explanations never leave the server in a quiz payload; grading
// happens here, so the learner cannot read the answer key in dev tools.
function publicQuiz(quiz: Awaited<ReturnType<typeof readQuiz>>) {
  if (!quiz) return null;
  return {
    ...quiz,
    questions: quiz.questions.map(({ answer: _answer, explanation: _explanation, ...question }) => question),
    attempts: quiz.attempts,
  };
}

const NewNote = z.object({
  title: z.string().min(1).max(200).optional(),
  topic: z.string().max(160).optional(),
  blocks: z.array(z.any()).max(500).optional(),
  noteId: z.string().optional(),
});

async function createNote(input: z.infer<typeof NewNote>): Promise<Note> {
  const stamp = now();
  return writeNote({
    id: newId("note"),
    title: (input.title || "Untitled note").trim().slice(0, 200),
    topic: (input.topic || "").trim().slice(0, 160),
    createdAt: stamp,
    updatedAt: stamp,
    blocks: (input.blocks || []) as Note["blocks"],
    source: { type: "manual" },
  });
}

export async function handleGlintApi(request: IncomingMessage, response: ServerResponse, url: URL): Promise<boolean> {
  const path = segment(url);
  if (path[0] !== "api") return false;

  try {
    await ensureWorkspace();

    // --- status -----------------------------------------------------------
    if (url.pathname === "/api/glint/status" && request.method === "GET") {
      const [notes, canvases, diagrams, recordings, sessions, quizzes, transcription] = await Promise.all([
        listNotes(),
        listCanvases(),
        listDiagrams(),
        listRecordings(),
        listSessions(),
        listQuizzes(),
        transcribeStatus(),
      ]);
      json(response, 200, {
        workspace: workspaceRoot(),
        provider,
        model: provider === "ollama" ? ollamaModel : anthropicModel,
        plan: planStatus(),
        transcription,
        counts: {
          notes: notes.length,
          canvases: canvases.length,
          diagrams: diagrams.length,
          recordings: recordings.length,
          sessions: sessions.length,
          quizzes: quizzes.length,
        },
      });
      return true;
    }

    // --- notes ------------------------------------------------------------
    if (url.pathname === "/api/notes" && request.method === "GET") {
      json(response, 200, { notes: (await listNotes()).map(summarizeNote) });
      return true;
    }
    if (url.pathname === "/api/notes" && request.method === "POST") {
      const note = await createNote(NewNote.parse(await readJson(request)));
      json(response, 201, note);
      return true;
    }
    if (path[1] === "notes" && path[2] && path.length === 3) {
      const id = IdPath.parse(path[2]);
      if (request.method === "GET") {
        const note = await readNote(id);
        if (!note) return json(response, 404, { error: "That note no longer exists." }), true;
        json(response, 200, note);
        return true;
      }
      if (request.method === "PUT") {
        const existing = await readNote(id);
        if (!existing) return json(response, 404, { error: "That note no longer exists." }), true;
        const body = NewNote.parse(await readJson(request));
        const updated = await writeNote({
          ...existing,
          title: body.title ? body.title.trim().slice(0, 200) : existing.title,
          topic: body.topic !== undefined ? body.topic.trim().slice(0, 160) : existing.topic,
          blocks: body.blocks !== undefined ? (body.blocks as Note["blocks"]) : existing.blocks,
          updatedAt: now(),
        });
        json(response, 200, updated);
        return true;
      }
      if (request.method === "DELETE") {
        json(response, 200, { deleted: await deleteNote(id) });
        return true;
      }
    }

    // --- canvases ---------------------------------------------------------
    if (url.pathname === "/api/canvases" && request.method === "GET") {
      const canvases = (await listCanvases()).map((canvas) => ({
        id: canvas.id,
        title: canvas.title,
        noteId: canvas.noteId,
        strokeCount: canvas.strokes.length,
        audio: canvas.audio,
        updatedAt: canvas.updatedAt,
      }));
      json(response, 200, { canvases });
      return true;
    }
    if (url.pathname === "/api/canvases" && request.method === "POST") {
      const body = await readJson(request);
      const stamp = now();
      const canvas = await writeCanvas({
        id: newId("canvas"),
        noteId: typeof body.noteId === "string" ? body.noteId : null,
        title: String(body.title || "Untitled canvas").trim().slice(0, 200),
        createdAt: stamp,
        updatedAt: stamp,
        width: Math.min(Number(body.width) || 1200, 20000),
        height: Math.min(Number(body.height) || 800, 20000),
        audio:
          body.audio && typeof body.audio.recordingId === "string"
            ? { recordingId: body.audio.recordingId, offsetMs: Math.max(0, Number(body.audio.offsetMs) || 0) }
            : null,
        strokes: [],
      });
      json(response, 201, canvas);
      return true;
    }
    if (path[1] === "canvases" && path[2] && path.length === 3) {
      const id = IdPath.parse(path[2]);
      if (request.method === "GET") {
        const canvas = await readCanvas(id);
        if (!canvas) return json(response, 404, { error: "That canvas no longer exists." }), true;
        json(response, 200, canvas);
        return true;
      }
      if (request.method === "PUT") {
        const existing = await readCanvas(id);
        if (!existing) return json(response, 404, { error: "That canvas no longer exists." }), true;
        const body = await readJson(request);
        const canvas = Canvas.parse({
          ...existing,
          title: body.title ? String(body.title).trim().slice(0, 200) : existing.title,
          noteId: body.noteId !== undefined ? body.noteId : existing.noteId,
          audio: body.audio !== undefined ? body.audio : existing.audio,
          strokes: body.strokes !== undefined ? body.strokes : existing.strokes,
          updatedAt: now(),
        });
        json(response, 200, await writeCanvas(canvas));
        return true;
      }
      if (request.method === "DELETE") {
        json(response, 200, { deleted: await deleteCanvas(id) });
        return true;
      }
    }

    // --- diagrams ---------------------------------------------------------
    if (url.pathname === "/api/diagrams" && request.method === "GET") {
      json(response, 200, { diagrams: await listDiagrams() });
      return true;
    }
    if (url.pathname === "/api/diagram" && request.method === "POST") {
      const body = await readJson(request);
      const prompt = String(body.prompt || "").trim();
      if (!prompt) return json(response, 400, { error: "Describe the diagram first." }), true;
      const diagram = await textToDiagram({
        prompt,
        title: body.title ? String(body.title) : undefined,
        noteId: typeof body.noteId === "string" ? body.noteId : null,
      });
      json(response, 201, { diagram, svgUrl: `/api/diagrams/${diagram.id}/svg` });
      return true;
    }
    if (path[1] === "diagrams" && path[2] && path[3] === "svg" && path.length === 4 && request.method === "GET") {
      const id = IdPath.parse(path[2]);
      const svg = await readDiagramSvg(id);
      if (!svg) return json(response, 404, { error: "That diagram no longer exists." }), true;
      response.writeHead(200, {
        "content-type": "image/svg+xml; charset=utf-8",
        "cache-control": "no-store",
        "x-content-type-options": "nosniff",
        "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'",
      });
      response.end(svg);
      return true;
    }
    if (path[1] === "diagrams" && path[2] && path.length === 3 && request.method === "DELETE") {
      const id = IdPath.parse(path[2]);
      json(response, 200, { deleted: await deleteDiagram(id) });
      return true;
    }
    if (path[1] === "diagrams" && path[2] && path.length === 3 && request.method === "GET") {
      const diagram = await readDiagram(IdPath.parse(path[2]));
      if (!diagram) return json(response, 404, { error: "That diagram no longer exists." }), true;
      json(response, 200, { ...diagram, svgUrl: `/api/diagrams/${diagram.id}/svg` });
      return true;
    }

    // --- recordings -------------------------------------------------------
    if (url.pathname === "/api/recordings" && request.method === "GET") {
      json(response, 200, { recordings: await listRecordings() });
      return true;
    }
    if (url.pathname === "/api/recordings" && request.method === "POST") {
      const bytes = await readBody(request, audioBytes);
      if (!bytes.length) return json(response, 400, { error: "No audio was received." }), true;
      const mime = String(request.headers["x-glint-mime"] || "audio/webm").slice(0, 120);
      const title = String(request.headers["x-glint-title"] || "Class recording").trim().slice(0, 200) || "Class recording";
      const noteId = String(request.headers["x-glint-note-id"] || "").trim() || null;
      const durationMs = Math.max(0, Number(request.headers["x-glint-duration-ms"]) || 0);

      const id = newId("recording");
      const file = await writeAudio(id, mime, bytes);
      const recording = await writeRecording({
        id,
        noteId: noteId && /^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/.test(noteId) ? noteId : null,
        title,
        createdAt: now(),
        durationMs: Math.round(durationMs),
        mime,
        file,
        bytes: bytes.length,
        transcript: { status: "pending", engine: "whisper.cpp", model: "", error: null, segments: [] },
        lectureNoteId: null,
      });
      json(response, 201, recording);
      return true;
    }
    if (path[1] === "recordings" && path[2] && path[3] === "audio" && path.length === 4 && request.method === "GET") {
      const recording = await readRecording(IdPath.parse(path[2]));
      if (!recording) return json(response, 404, { error: "That recording no longer exists." }), true;
      const body = await readFile(audioPath(recording.file));
      response.writeHead(200, {
        "content-type": recording.mime,
        "cache-control": "no-store",
        "x-content-type-options": "nosniff",
        "content-length": String(body.length),
      });
      response.end(body);
      return true;
    }
    if (path[1] === "recordings" && path[2] && path[3] === "transcribe" && path.length === 4 && request.method === "POST") {
      const id = IdPath.parse(path[2]);
      const recording = await readRecording(id);
      if (!recording) return json(response, 404, { error: "That recording no longer exists." }), true;
      try {
        const result = await transcribeAudio(audioPath(recording.file));
        const updated = await writeRecording({
          ...recording,
          transcript: { status: "ready", engine: result.engine, model: result.model, error: null, segments: result.segments },
        });
        json(response, 200, updated);
      } catch (error) {
        const updated = await writeRecording({
          ...recording,
          transcript: { ...recording.transcript, status: "failed", error: errorText(error).slice(0, 400) },
        });
        json(response, 502, { error: errorText(error), recording: updated });
      }
      return true;
    }
    if (path[1] === "recordings" && path[2] && path[3] === "distill" && path.length === 4 && request.method === "POST") {
      const id = IdPath.parse(path[2]);
      const recording = await readRecording(id);
      if (!recording) return json(response, 404, { error: "That recording no longer exists." }), true;
      const { note, concepts } = await distillRecording(recording);
      const updated = await writeRecording({ ...recording, lectureNoteId: note.id });
      json(response, 201, { note, concepts, recording: updated });
      return true;
    }
    if (path[1] === "recordings" && path[2] && path.length === 3 && request.method === "DELETE") {
      const id = IdPath.parse(path[2]);
      const recording = await readRecording(id);
      if (recording) {
        await rm(audioPath(recording.file)).catch(() => undefined);
        await rm(join(workspaceRoot(), "recordings", `${id}.json`)).catch(() => undefined);
      }
      json(response, 200, { deleted: Boolean(recording) });
      return true;
    }

    // --- tutor ------------------------------------------------------------
    if (url.pathname === "/api/tutor" && request.method === "GET") {
      json(response, 200, { sessions: await listSessions() });
      return true;
    }
    if (url.pathname === "/api/tutor" && request.method === "POST") {
      const body = await readJson(request);
      const session = await startSession({
        topic: typeof body.topic === "string" ? body.topic : undefined,
        noteIds: Array.isArray(body.noteIds) ? body.noteIds.filter((id: unknown) => typeof id === "string") : [],
        recordingIds: Array.isArray(body.recordingIds) ? body.recordingIds.filter((id: unknown) => typeof id === "string") : [],
      });
      json(response, 201, session);
      return true;
    }
    if (path[1] === "tutor" && path[2] && path[3] === "message" && path.length === 4 && request.method === "POST") {
      const body = await readJson(request);
      const text = String(body.text || "").trim();
      if (!text) return json(response, 400, { error: "Type a message for the tutor first." }), true;
      const result = await tutorTurn(IdPath.parse(path[2]), text);
      json(response, 200, { text: result.text, concept: result.concept, visual: result.visual, session: result.session });
      return true;
    }
    if (path[1] === "tutor" && path[2] && path.length === 3 && request.method === "GET") {
      const session = await readSession(IdPath.parse(path[2]));
      if (!session) return json(response, 404, { error: "That session no longer exists." }), true;
      json(response, 200, session);
      return true;
    }

    // --- quizzes and mastery ---------------------------------------------
    if (url.pathname === "/api/quiz" && request.method === "POST") {
      const body = await readJson(request);
      const quiz = await generateQuiz({
        sessionId: typeof body.sessionId === "string" ? body.sessionId : undefined,
        noteIds: Array.isArray(body.noteIds) ? body.noteIds.filter((id: unknown) => typeof id === "string") : undefined,
        count: Number(body.count) || undefined,
      });
      json(response, 201, publicQuiz(quiz));
      return true;
    }
    if (path[1] === "quiz" && path[2] && path[3] === "grade" && path.length === 4 && request.method === "POST") {
      const body = await readJson(request);
      const answers = Array.isArray(body.answers) ? body.answers : [];
      const { quiz, attempt } = await gradeAttempt(IdPath.parse(path[2]), { answers });
      const feedback = attempt.answers.map((answer) => ({
        ...answer,
        question: quiz.questions.find((question) => question.id === answer.questionId) || null,
      }));
      json(response, 200, { attempt, feedback, mastery: await listMastery() });
      return true;
    }
    if (path[1] === "quiz" && path[2] && path.length === 3 && request.method === "GET") {
      const quiz = await publicQuiz(await readQuiz(IdPath.parse(path[2])));
      if (!quiz) return json(response, 404, { error: "That quiz no longer exists." }), true;
      json(response, 200, quiz);
      return true;
    }
    if (url.pathname === "/api/mastery" && request.method === "GET") {
      const mastery = await listMastery();
      const topics = Object.entries(mastery.topics)
        .map(([key, value]) => ({ key, ...value }))
        .sort((a, b) => b.attempts - a.attempts);
      json(response, 200, { topics });
      return true;
    }

    json(response, 404, { error: "Not found." });
    return true;
  } catch (error) {
    json(response, errorStatus(error), { error: errorText(error) });
    return true;
  }
}
