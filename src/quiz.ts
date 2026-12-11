import { z } from "zod";
import { completeText, extractJson } from "./model.js";
import { noteText, sessionMaterial } from "./tutor.js";
import {
  newId,
  now,
  readMastery,
  readNote,
  readQuiz,
  readSession,
  writeMastery,
  writeQuiz,
  type Attempt,
  type Question,
  type Quiz,
} from "./workspace.js";

const GENERATE_SYSTEM = `you write quizzes for a notes app called glint. questions come ONLY from the material the tutor actually taught in this session: the concepts list and the conversation. do not invent topics, do not test trivia the tutor never covered.

reply with json only, no prose and no code fences:
{
  "questions": [
    {
      "topic": "short subject, lowercase",
      "concept": "the exact concept name from the concepts list when one applies",
      "prompt": "the question",
      "kind": "mcq" or "short",
      "options": ["choice a", "choice b", "choice c", "choice d"],
      "answer": "the correct choice text for mcq, or the expected answer for short",
      "explanation": "one or two sentences explaining why the answer is right, referencing the material",
      "difficulty": "easy" | "medium" | "hard"
    }
  ]
}

rules:
- 4 to 8 questions, mixed difficulty, covering the taught concepts broadly rather than repeating one idea.
- mcq needs exactly 4 plausible options and "answer" must match one option character for character.
- short answers must be gradeable from a one-line reply: a term, a number, or a short phrase.
- explanations teach the point, they do not just restate the answer.`;

const GRADE_SYSTEM = `you grade one short-answer quiz response.

reply with json only:
{ "correct": true or false, "feedback": "one sentence saying why it is right or what it missed" }

rules:
- accept equivalent phrasing, synonyms, and harmless typos.
- correct means the response captures the essential fact in the expected answer.
- keep feedback specific and kind.`;

const QuestionShape = z.object({
  topic: z.string().min(1).max(200),
  concept: z.string().max(200).default(""),
  prompt: z.string().min(1).max(1200),
  kind: z.enum(["mcq", "short"]),
  options: z.array(z.string().max(300)).max(6).default([]),
  answer: z.string().min(1).max(600),
  explanation: z.string().min(1).max(1200),
  difficulty: z.enum(["easy", "medium", "hard"]).default("medium"),
});

function parseFirstJson(raw: string): unknown {
  const start = raw.search(/[[{]/);
  if (start < 0) throw new Error("no json");
  return JSON.parse(raw.slice(start));
}

async function materialFromNotes(noteIds: string[]): Promise<string> {
  const parts: string[] = [];
  for (const id of noteIds.slice(0, 12)) {
    const note = await readNote(id);
    if (note) parts.push(noteText(note));
  }
  return parts.join("\n\n---\n\n");
}

export interface GenerateQuizInput {
  sessionId?: string;
  noteIds?: string[];
  count?: number;
}

// The quiz is generated from what the tutor actually taught: the session's
// concept list first, the conversation second, the underlying notes as base
// material. Nothing outside that scope is fair game.
export async function generateQuiz(input: GenerateQuizInput): Promise<Quiz> {
  const session = input.sessionId ? await readSession(input.sessionId) : null;
  if (input.sessionId && !session) throw new Error("That tutoring session no longer exists.");
  if (session && !session.concepts.length) {
    throw new Error("The tutor has not taught any quiz-ready concepts yet.");
  }

  const material = session ? await sessionMaterial(session.id) : await materialFromNotes(input.noteIds || []);
  if (!material.trim()) throw new Error("There is no material to quiz on yet.");

  const taught = session?.concepts.length ? session.concepts.join(", ") : "derive concepts from the selected notes";
  const conversation = session
    ? session.turns
        .slice(-24)
        .map((turn) => `${turn.role}: ${turn.text}`)
        .join("\n")
    : "";

  const count = Math.min(Math.max(input.count ?? 6, 3), 12);
  const raw = await completeText(
    GENERATE_SYSTEM,
    `taught concepts: ${taught}\n\ntopic: ${session?.topic || "class notes"}\n\nmaterial:\n${material.slice(0, 40000)}${
      conversation ? `\n\nwhat the tutor actually taught in this session:\n${conversation.slice(0, 12000)}` : ""
    }\n\nwrite ${count} questions as json.`,
    { maxTokens: 4000, temperature: 0.4 },
  );

  let parsed: { questions?: unknown[] };
  try {
    parsed = parseFirstJson(raw) as { questions?: unknown[] };
  } catch {
    throw new Error("The model could not write that quiz. Try again.");
  }

  const questions: Question[] = [];
  for (const entry of Array.isArray(parsed.questions) ? parsed.questions : []) {
    const candidate = QuestionShape.safeParse(entry);
    if (!candidate.success) continue;
    const question = candidate.data;
    if (question.kind === "mcq" && question.options.length < 2) continue;
    // A multiple-choice answer must match one of its own options, otherwise it
    // could never be graded correctly.
    if (question.kind === "mcq" && !question.options.some((option) => normalize(option) === normalize(question.answer))) {
      continue;
    }
    questions.push({ ...question, id: newId("question") });
  }
  if (!questions.length) throw new Error("The model could not write that quiz. Try again.");

  const quiz: Quiz = {
    id: newId("quiz"),
    sessionId: session?.id || "adhoc",
    noteIds: session?.noteIds ?? (input.noteIds || []),
    topic: session?.topic || "class notes",
    createdAt: now(),
    questions,
    attempts: [],
  };
  return writeQuiz(quiz);
}

function normalize(value: string): string {
  return value.trim().toLowerCase().replace(/\s+/g, " ").replace(/[.!?;,]+$/, "");
}

// Exact for multiple choice; a model judge for short answers, with a fallback
// check so a model hiccup never silently fails the attempt.
async function gradeOne(question: Question, response: string): Promise<{ correct: boolean; feedback: string }> {
  const given = response.trim();
  if (!given) return { correct: false, feedback: "No answer was given for this question." };

  if (question.kind === "mcq") {
    const correct = normalize(given) === normalize(question.answer);
    return {
      correct,
      feedback: correct ? question.explanation : `The correct answer is "${question.answer}". ${question.explanation}`,
    };
  }

  try {
    const raw = await completeText(
      GRADE_SYSTEM,
      `question: ${question.prompt}\nexpected answer: ${question.answer}\nconcept: ${question.concept}\nlearner replied: ${given}`,
      { maxTokens: 400, temperature: 0 },
    );
    const parsed = parseFirstJson(raw) as { correct?: boolean; feedback?: string };
    if (typeof parsed.correct === "boolean") {
      const feedback =
        parsed.feedback ||
        (parsed.correct ? question.explanation : `The expected answer was "${question.answer}".`);
      return { correct: parsed.correct, feedback: feedback.slice(0, 1200) };
    }
  } catch {
    // Fall through to the deterministic check below.
  }

  const expected = normalize(question.answer);
  const actual = normalize(given);
  const correct = expected === actual || (expected.length > 3 && actual.includes(expected));
  return {
    correct,
    feedback: correct ? question.explanation : `The expected answer was "${question.answer}". ${question.explanation}`,
  };
}

export interface GradeInput {
  answers: Array<{ questionId: string; response: string }>;
}

export async function gradeAttempt(quizId: string, input: GradeInput): Promise<{ quiz: Quiz; attempt: Attempt }> {
  const quiz = await readQuiz(quizId);
  if (!quiz) throw new Error("That quiz no longer exists.");

  const byId = new Map(quiz.questions.map((question) => [question.id, question]));
  const answers: Attempt["answers"] = [];

  for (const given of input.answers) {
    const question = byId.get(given.questionId);
    if (!question) continue;
    const result = await gradeOne(question, given.response || "");
    answers.push({
      questionId: question.id,
      response: (given.response || "").slice(0, 2000),
      correct: result.correct,
      feedback: result.feedback,
    });
  }

  const attempt: Attempt = {
    id: newId("attempt"),
    at: now(),
    answers,
    correct: answers.filter((answer) => answer.correct).length,
    total: quiz.questions.length,
  };

  quiz.attempts.push(attempt);
  const saved = await writeQuiz(quiz);
  await recordMastery(saved, attempt);
  return { quiz: saved, attempt };
}

// Mastery is tracked per taught concept (falling back to the topic), so a
// later quiz can weight whatever the learner keeps missing.
export async function recordMastery(quiz: Quiz, attempt: Attempt): Promise<void> {
  const mastery = await readMastery();
  for (const answer of attempt.answers) {
    const question = quiz.questions.find((item) => item.id === answer.questionId);
    if (!question) continue;
    const key = (question.concept || question.topic || "general").toLowerCase();
    const entry = mastery.topics[key] || {
      topic: question.concept || question.topic,
      correct: 0,
      wrong: 0,
      score: 0.5,
      attempts: 0,
      updatedAt: 0,
    };
    if (answer.correct) entry.correct += 1;
    else entry.wrong += 1;
    entry.attempts += 1;
    entry.score = Number((entry.correct / entry.attempts).toFixed(3));
    entry.updatedAt = now();
    mastery.topics[key] = entry;
  }
  await writeMastery(mastery);
}

export async function listMastery() {
  return readMastery();
}
