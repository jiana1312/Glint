import assert from "node:assert/strict";
import test from "node:test";
import {
  clampPoint,
  containRect,
  defaultState,
  mapPoint,
  normalizeState,
  trimMessages,
} from "../public/core.mjs";

test("clampPoint bounds coordinates and supplies a label", () => {
  assert.deepEqual(clampPoint({ x: -0.2, y: 1.4, label: "" }), {
    x: 0,
    y: 1,
    label: "Look here",
  });
  assert.equal(clampPoint({ x: Number.NaN, y: 0.5, label: "Invalid" }), null);
  assert.equal(clampPoint(null), null);
});

test("containRect fits wide media inside a square container", () => {
  assert.deepEqual(containRect(1000, 1000, 1600, 900), {
    left: 0,
    top: 218.75,
    width: 1000,
    height: 562.5,
  });
  assert.deepEqual(containRect(0, 100, 100, 100), { left: 0, top: 0, width: 0, height: 0 });
});

test("mapPoint accounts for object-contain letterboxing", () => {
  assert.deepEqual(mapPoint({ x: 0.5, y: 0.5, label: "Center" }, 1000, 1000, 1600, 900), {
    left: 500,
    top: 500,
    label: "Center",
  });
  assert.deepEqual(mapPoint({ x: 0, y: 0, label: "Top left" }, 1000, 1000, 1600, 900), {
    left: 0,
    top: 218.75,
    label: "Top left",
  });
});

test("trimMessages keeps only the newest messages", () => {
  const messages = Array.from({ length: 45 }, (_, id) => ({ id }));
  assert.deepEqual(trimMessages(messages).map(({ id }) => id), Array.from({ length: 40 }, (_, index) => index + 5));
  assert.deepEqual(trimMessages(null), []);
});

test("normalizeState applies safe defaults and caps history", () => {
  const original = normalizeState(null);
  original.preferences.speakAnswers = false;
  assert.equal(defaultState.preferences.speakAnswers, true);

  const messages = Array.from({ length: 42 }, (_, id) => ({ id }));
  assert.deepEqual(normalizeState({
    version: 1,
    preferences: { speakAnswers: false, autoCapture: false, hasSeenWelcome: true },
    messages,
  }), {
    version: 1,
    preferences: { speakAnswers: false, autoCapture: false, hasSeenWelcome: true },
    messages: messages.slice(-40),
    lessonId: null,
  });
});
