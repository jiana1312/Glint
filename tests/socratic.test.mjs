import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

test("screen guidance and notes tutoring both forbid direct answers", async () => {
  const [server, tutor] = await Promise.all([
    readFile(new URL("../src/server.ts", import.meta.url), "utf8"),
    readFile(new URL("../src/tutor.ts", import.meta.url), "utf8"),
  ]);

  for (const prompt of [server, tutor]) {
    assert.match(prompt, /never give the direct answer/i);
    assert.match(prompt, /final result/i);
    assert.match(prompt, /finished code/i);
  }
});

test("the screen tutor uses progressive hints and leaves work to the learner", async () => {
  const server = await readFile(new URL("../src/server.ts", import.meta.url), "utf8");
  assert.match(server, /progressive disclosure/i);
  assert.match(server, /leave the final arithmetic to them/i);
  assert.match(server, /one concrete thing for the person to try or answer/i);
});

test("the screen client sends the last learner and tutor turns with a follow-up", async () => {
  const app = await readFile(new URL("../public/app.js", import.meta.url), "utf8");
  assert.match(app, /previousQuestion:\s*previousPerson\?\.text/);
  assert.match(app, /previousAnswer:\s*previousAssistant\?\.text/);
});

test("the notes tutor verifies progress before advancing a lesson", async () => {
  const tutor = await readFile(new URL("../src/tutor.ts", import.meta.url), "utf8");
  assert.match(tutor, /progress report/i);
  assert.match(tutor, /advance exactly one step/i);
  assert.match(tutor, /ask one focused follow-up question/i);
  assert.match(tutor, /never restart the lesson/i);
});
