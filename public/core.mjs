export const defaultState = Object.freeze({
  version: 1,
  preferences: {
    speakAnswers: true,
    autoCapture: true,
    hasSeenWelcome: false,
  },
  messages: [],
  lessonId: null,
});

export function clampPoint(point) {
  if (!point || !Number.isFinite(point.x) || !Number.isFinite(point.y)) return null;
  return {
    x: Math.min(1, Math.max(0, point.x)),
    y: Math.min(1, Math.max(0, point.y)),
    label: String(point.label || "Look here").slice(0, 80),
  };
}

export function containRect(containerWidth, containerHeight, mediaWidth, mediaHeight) {
  if (![containerWidth, containerHeight, mediaWidth, mediaHeight].every((value) => value > 0)) {
    return { left: 0, top: 0, width: 0, height: 0 };
  }
  const scale = Math.min(containerWidth / mediaWidth, containerHeight / mediaHeight);
  const width = mediaWidth * scale;
  const height = mediaHeight * scale;
  return {
    left: (containerWidth - width) / 2,
    top: (containerHeight - height) / 2,
    width,
    height,
  };
}

export function mapPoint(point, containerWidth, containerHeight, mediaWidth, mediaHeight) {
  const safe = clampPoint(point);
  if (!safe) return null;
  const rect = containRect(containerWidth, containerHeight, mediaWidth, mediaHeight);
  return {
    left: rect.left + safe.x * rect.width,
    top: rect.top + safe.y * rect.height,
    label: safe.label,
  };
}

export function trimMessages(messages, limit = 40) {
  return Array.isArray(messages) ? messages.slice(-limit) : [];
}

export function normalizeState(value) {
  if (!value || value.version !== 1 || !value.preferences) return structuredClone(defaultState);
  return {
    version: 1,
    preferences: {
      speakAnswers: value.preferences.speakAnswers !== false,
      autoCapture: value.preferences.autoCapture !== false,
      hasSeenWelcome: value.preferences.hasSeenWelcome === true,
    },
    messages: trimMessages(value.messages),
    lessonId: typeof value.lessonId === "string" ? value.lessonId : null,
  };
}
