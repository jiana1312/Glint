import Anthropic from "@anthropic-ai/sdk";
import { loadEnv } from "./env.js";

loadEnv();

// Text-only model access for the Glint Notes features (diagram generation,
// tutoring, lecture distillation, quizzing). It mirrors the provider choice
// made for vision questions in server.ts: Ollama by default, Anthropic when a
// credential is present, `AI_PROVIDER` overriding both.
export const provider: "anthropic" | "ollama" =
  (process.env.AI_PROVIDER?.trim().toLowerCase() ||
    (process.env.ANTHROPIC_API_KEY?.trim() ? "anthropic" : "ollama")) as "anthropic" | "ollama";

export const anthropicModel = process.env.ANTHROPIC_MODEL?.trim() || "claude-opus-5-5";
export const ollamaUrl = (process.env.OLLAMA_URL?.trim() || "http://127.0.0.1:11434").replace(/\/+$/, "");
export const ollamaModel = process.env.OLLAMA_MODEL?.trim() || "moondream";

const modelTimeoutMs = 180_000;

let anthropicClient: Anthropic | null = null;
function anthropic(): Anthropic {
  if (!anthropicClient) {
    const key = process.env.ANTHROPIC_API_KEY?.trim();
    anthropicClient = new Anthropic(key ? { apiKey: key } : {});
  }
  return anthropicClient;
}

export class ModelError extends Error {}

export async function completeText(
  system: string,
  prompt: string,
  options: { maxTokens?: number; temperature?: number } = {},
): Promise<string> {
  const maxTokens = options.maxTokens ?? 1600;

  if (provider === "anthropic") {
    const message = await anthropic().messages.create({
      model: anthropicModel,
      max_tokens: maxTokens,
      system,
      messages: [{ role: "user", content: prompt }],
    });
    const text = message.content
      .filter((block): block is Anthropic.TextBlock => block.type === "text")
      .map((block) => block.text)
      .join("\n")
      .trim();
    if (!text) throw new ModelError("The model returned an empty response.");
    return text;
  }

  const result = await fetch(`${ollamaUrl}/api/chat`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      model: ollamaModel,
      stream: false,
      think: false,
      keep_alive: "24h",
      messages: [
        { role: "system", content: system },
        { role: "user", content: prompt },
      ],
      options: { temperature: options.temperature ?? 0.7, num_predict: maxTokens },
    }),
    signal: AbortSignal.timeout(modelTimeoutMs),
  });

  if (!result.ok) {
    throw new ModelError(`The local model request failed (${result.status}).`);
  }
  const body = (await result.json()) as { message?: { content?: string } };
  const text = body.message?.content?.trim() || "";
  if (!text) throw new ModelError("The model returned an empty response.");
  return text;
}

// Models frequently wrap JSON in prose or fences; pull out the first balanced
// object or array so callers can parse structured results reliably.
export function extractJson(text: string): string {
  const fenced = text.match(/```(?:json)?\s*([\s\S]*?)```/i);
  const candidate = fenced?.[1] || text;
  const start = candidate.search(/[[{]/);
  if (start < 0) return candidate.trim();

  const open = candidate[start];
  const close = open === "{" ? "}" : "]";
  let depth = 0;
  let inString = false;
  let escaped = false;

  for (let index = start; index < candidate.length; index += 1) {
    const char = candidate[index];
    if (inString) {
      if (escaped) escaped = false;
      else if (char === "\\") escaped = true;
      else if (char === '"') inString = false;
      continue;
    }
    if (char === '"') inString = true;
    else if (char === open) depth += 1;
    else if (char === close) {
      depth -= 1;
      if (depth === 0) return candidate.slice(start, index + 1);
    }
  }
  return candidate.slice(start).trim();
}

export async function completeJson<T>(system: string, prompt: string, parse: (value: unknown) => T): Promise<T> {
  const text = await completeText(system, prompt, { temperature: 0.4 });
  try {
    return parse(JSON.parse(extractJson(text)));
  } catch (error) {
    throw new ModelError(`The model returned unusable JSON: ${(error as Error).message}`);
  }
}