import { completeText } from "./model.js";
import { newId, now, writeNote, type Block, type Note, type Recording } from "./workspace.js";

const LECTURE_SYSTEM = `you turn a class transcript into structured lecture notes for a notes app called glint.

reply with json only, no prose and no code fences:
{
  "title": "short lecture title",
  "topic": "the single subject this lecture is about",
  "summary": "two or three sentences explaining the central idea",
  "concepts": ["concept you actually taught", "..."],
  "sections": [{ "heading": "section name", "bullets": ["one concrete takeaway", "..."] }],
  "definitions": [{ "term": "term used in class", "meaning": "meaning supported by the transcript" }],
  "examples": [{ "label": "short name", "explanation": "the worked example or application from class" }],
  "reviewQuestions": ["question answerable from these notes"],
  "uncertainties": ["claim or wording the audio did not make clear"],
  "keyMoments": [{ "time": <seconds into the audio>, "label": "what happens here" }]
}

rules:
- only use what the transcript supports. never invent material that was not said.
- remove greetings, repetition, filler, classroom management, and transcription debris.
- preserve formulas, dates, names, technical terms, and teacher corrections exactly when clear.
- if wording is uncertain or contradictory, put it in uncertainties instead of silently guessing.
- 3 to 6 sections, 2 to 5 bullets each. bullets are specific claims, not vague labels like "introduction".
- order sections as the ideas were taught, but combine repeated explanations.
- definitions and examples may be empty arrays; never fabricate them to fill the schema.
- include 3 to 6 concise review questions that require recall or explanation, never the answers.
- concepts are the teachable ideas a tutor could later explain one at a time, 4 to 12 of them, lowercase.
- keyMoments are the 3 to 8 moments worth jumping back to; time must be a number of seconds present in the transcript.
- write in clear, plain English. this is study material, not a summary of the recording process.`;

function clock(seconds: number): string {
  const total = Math.max(0, Math.round(seconds));
  const minutes = Math.floor(total / 60);
  const rest = total % 60;
  return `${minutes}:${String(rest).padStart(2, "0")}`;
}

function transcriptText(recording: Recording): string {
  const lines = recording.transcript.segments.map((segment) => `[${clock(segment.start)}] ${segment.text}`);
  const full = lines.join("\n");
  // Keep the request bounded; a very long lecture is truncated rather than
  // split into multiple model calls in this first pass.
  return full.length > 60_000 ? `${full.slice(0, 60_000)}\n[transcript truncated]` : full;
}

export interface LectureResult {
  note: Note;
  concepts: string[];
}

type StructuredLecture = {
  title?: string;
  topic?: string;
  summary?: string;
  concepts?: string[];
  sections?: Array<{ heading?: string; bullets?: string[] }>;
  definitions?: Array<{ term?: string; meaning?: string }>;
  examples?: Array<{ label?: string; explanation?: string }>;
  reviewQuestions?: string[];
  uncertainties?: string[];
  keyMoments?: Array<{ time?: number; label?: string }>;
};

export function lectureBlocks(parsed: StructuredLecture, recordingId: string): Block[] {
  const blocks: Block[] = [];
  const addSection = (heading: string, lines: string[]) => {
    const clean = lines.map((line) => String(line).trim()).filter(Boolean);
    if (!clean.length) return;
    blocks.push({ id: newId("block"), type: "heading", text: heading });
    blocks.push({ id: newId("block"), type: "text", text: clean.join("\n").slice(0, 40000) });
  };

  if (parsed.summary?.trim()) addSection("Overview", [parsed.summary.trim()]);
  for (const section of parsed.sections || []) {
    const heading = String(section.heading || "").trim();
    if (heading) addSection(heading.slice(0, 400), (section.bullets || []).map((bullet) => `• ${bullet}`));
  }
  addSection("Key terms", (parsed.definitions || []).map((item) => item.term && item.meaning ? `${item.term} — ${item.meaning}` : ""));
  addSection("Examples from class", (parsed.examples || []).map((item) => item.explanation ? `${item.label ? `${item.label}: ` : ""}${item.explanation}` : ""));
  addSection("Check your understanding", (parsed.reviewQuestions || []).map((question, index) => `${index + 1}. ${question}`));
  addSection("Needs review", (parsed.uncertainties || []).map((item) => `• ${item}`));
  const moments = (parsed.keyMoments || [])
    .filter((moment) => moment.label && Number.isFinite(Number(moment.time)))
    .sort((a, b) => Number(a.time) - Number(b.time))
    .map((moment) => `${clock(Number(moment.time))} — ${String(moment.label).trim()}`);
  addSection("Key moments", moments);
  blocks.push({ id: newId("block"), type: "recording", recordingId });
  return blocks;
}

// Turn a finished transcript into a structured, searchable note. The note
// keeps timestamps so every section can be jumped back to in the audio.
export async function distillRecording(recording: Recording): Promise<LectureResult> {
  if (recording.transcript.status !== "ready" || !recording.transcript.segments.length) {
    throw new Error("That recording has no transcript yet.");
  }

  const raw = await completeText(
    LECTURE_SYSTEM,
    `transcript of "${recording.title}":\n\n${transcriptText(recording)}`,
    { maxTokens: 4000, temperature: 0.3 },
  );

  let parsed: StructuredLecture;
  try {
    const jsonStart = raw.indexOf("{");
    parsed = JSON.parse(raw.slice(jsonStart));
  } catch {
    throw new Error("The model could not structure that transcript. Try again.");
  }

  const id = newId("note");
  const stamp = now();
  const blocks = lectureBlocks(parsed, recording.id);

  if (!blocks.length) throw new Error("No notes could be extracted from that recording.");

  const note = await writeNote({
    id,
    title: String(parsed.title || recording.title).trim().slice(0, 200) || recording.title,
    topic: String(parsed.topic || "").trim().slice(0, 160),
    createdAt: stamp,
    updatedAt: stamp,
    blocks,
    source: { type: "recording", refId: recording.id },
  });

  return { note, concepts: (parsed.concepts || []).map((concept) => String(concept).trim().slice(0, 200)).filter(Boolean) };
}
