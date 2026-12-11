import assert from "node:assert/strict";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

test("a tutor session cannot quiz material it has not taught", async () => {
  const workspace = await mkdtemp(join(tmpdir(), "glint-notes-test-"));
  process.env.GLINT_DIR = workspace;
  const [{ generateQuiz }, { writeSession }] = await Promise.all([
    import("../dist/quiz.js"),
    import("../dist/workspace.js"),
  ]);

  await writeSession({
    id: "session-empty",
    topic: "musical symmetry",
    noteIds: [],
    recordingIds: [],
    startedAt: Date.now(),
    updatedAt: Date.now(),
    concepts: [],
    turns: [],
  });

  await assert.rejects(
    generateQuiz({ sessionId: "session-empty" }),
    /has not taught any quiz-ready concepts/,
  );
  await rm(workspace, { recursive: true, force: true });
});

test("notes and lesson history are mirrored as local markdown documents", async () => {
  const workspace = await mkdtemp(join(tmpdir(), "glint-documents-test-"));
  process.env.GLINT_DIR = workspace;
  const { writeNote, writeSession } = await import("../dist/workspace.js");

  await writeNote({ id: "note-local", title: "Class notes", topic: "Music", createdAt: 1, updatedAt: 1, blocks: [{ id: "block-one", type: "text", text: "Cadences shape phrases." }], source: { type: "manual" } });
  await writeSession({ id: "session-local", topic: "Cadences", noteIds: ["note-local"], recordingIds: [], startedAt: 1, updatedAt: 2, concepts: ["cadence"], turns: [{ id: "turn-one", role: "tutor", text: "Listen for the resting point.", concept: "cadence", visual: null, at: 2 }] });

  assert.match(await readFile(join(workspace, "notes", "note-local.md"), "utf8"), /Cadences shape phrases/);
  assert.match(await readFile(join(workspace, "sessions", "session-local.md"), "utf8"), /Listen for the resting point/);
  await rm(workspace, { recursive: true, force: true });
});

test("speech transcripts become study notes instead of raw transcript dumps", async () => {
  const { lectureBlocks } = await import("../dist/lecture.js");
  const blocks = lectureBlocks({
    summary: "Cadences create resting points that shape musical phrases.",
    sections: [{ heading: "Phrase structure", bullets: ["Classical phrases often use balanced four-bar units."] }],
    definitions: [{ term: "Cadence", meaning: "A musical resting point." }],
    examples: [{ label: "Mozart", explanation: "A short idea repeats at a different pitch." }],
    reviewQuestions: ["How does a cadence shape a phrase?"],
    uncertainties: ["The final cadence type was unclear in the audio."],
    keyMoments: [{ time: 65, label: "Cadence comparison" }],
  }, "recording-one");
  const text = blocks.filter((block) => "text" in block).map((block) => block.text).join("\n");
  assert.match(text, /Cadences create resting points/);
  assert.match(text, /Cadence — A musical resting point/);
  assert.match(text, /How does a cadence shape a phrase/);
  assert.match(text, /1:05 — Cadence comparison/);
  assert.equal(blocks.at(-1).type, "recording");
});
