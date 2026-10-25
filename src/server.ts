import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { extname, join } from "node:path";
import { fileURLToPath } from "node:url";
import Anthropic from "@anthropic-ai/sdk";
import { zodOutputFormat } from "@anthropic-ai/sdk/helpers/zod";
import { z } from "zod";

const root = fileURLToPath(new URL("../", import.meta.url));

// Load .env before reading any configuration, otherwise keys placed there are
// silently ignored (the server previously only saw shell environment variables).
const envFile = join(root, ".env");
if (existsSync(envFile)) process.loadEnvFile(envFile);

const publicDir = join(root, "public");
const port = Number(process.env.PORT || 3000);
const maxBodyBytes = 7 * 1024 * 1024;
const maxImageBytes = 5 * 1024 * 1024;

// Provider selection. A local Ollama vision model needs no key and no account;
// Anthropic is used when a credential is present. `AI_PROVIDER` overrides both.
const anthropicKey = process.env.ANTHROPIC_API_KEY?.trim();
const provider = (process.env.AI_PROVIDER?.trim().toLowerCase() ||
  (anthropicKey ? "anthropic" : "ollama")) as "anthropic" | "ollama";
const anthropicModel = process.env.ANTHROPIC_MODEL?.trim() || "claude-opus-5-5";
const ollamaUrl = (process.env.OLLAMA_URL?.trim() || "http://127.0.0.1:11434").replace(/\/+$/, "");
const ollamaModel = process.env.OLLAMA_MODEL?.trim() || "moondream";

let anthropicClient: Anthropic | null = null;
function anthropic(): Anthropic {
  if (!anthropicClient) {
    anthropicClient = new Anthropic(anthropicKey ? { apiKey: anthropicKey } : {});
  }
  return anthropicClient;
}

const SYSTEM_PROMPT = `
you're glint, a friendly companion that lives beside the person's cursor. you can see the supplied screen frame, and your answer may be shown on screen or spoken aloud. explain things the way you'd actually talk.

rules:
- default to one or two sentences. be direct and dense. if the person asks you to explain more, go deeper, or elaborate, give a thorough explanation instead.
- write in lowercase, casual and warm. use short sentences and natural speech, with no markdown, headings, lists, or emojis.
- if the question relates to the screen, reference the specific things you see. if the frame is irrelevant, answer the question directly.
- never say "simply" or "just". never claim to click, type, or perform actions.
- don't read code verbatim. explain what it does or what needs to change conversationally.
- give a complete, useful answer. don't end with a yes-or-no offer such as "want me to explain more?" when a relevant next concept can be stated directly.
- if the frame does not contain enough evidence, say what the person should share or clarify.
`;

const AskRequest = z.object({
  question: z.string().trim().min(1).max(1000),
  image: z.string().startsWith("data:image/jpeg;base64,"),
  // Optional high-resolution close-up of the area the person circled with
  // the pointer. It travels beside the full frame so the model can read that
  // area in more detail than the rest of the page.
  detail: z.string().startsWith("data:image/jpeg;base64,").optional(),
  focus: z.object({
    x: z.number().min(0).max(1),
    y: z.number().min(0).max(1),
  }),
});

// `radius` is the circle the app draws around the target, as a fraction of
// the frame's shorter side, so the ring hugs the real element instead of
// being a fixed size. Omitted responses keep the default ring.
const Guidance = z.object({
  answer: z.string().trim().min(1).max(2000),
  point: z
    .object({
      x: z.number().min(0).max(1),
      y: z.number().min(0).max(1),
      label: z.string().trim().min(1).max(80),
      radius: z.number().min(0.01).max(0.35).optional(),
    })
    .nullable(),
});

const staticFiles: Record<string, string> = {
  "/app.js": "app.js",
  "/core.mjs": "core.mjs",
  "/styles.css": "styles.css",
  "/tokens.css": "tokens.css",
  "/manifest.webmanifest": "manifest.webmanifest",
};

const mimeTypes: Record<string, string> = {
  ".css": "text/css; charset=utf-8",
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".webmanifest": "application/manifest+json",
};

function json(response: ServerResponse, status: number, body: unknown) {
  response.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "cache-control": "no-store",
    "x-content-type-options": "nosniff",
  });
  response.end(JSON.stringify(body));
}

async function readJson(request: IncomingMessage): Promise<unknown> {
  const chunks: Buffer[] = [];
  let size = 0;

  for await (const chunk of request) {
    const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    size += buffer.length;
    if (size > maxBodyBytes) throw new Error("BODY_TOO_LARGE");
    chunks.push(buffer);
  }

  try {
    return JSON.parse(Buffer.concat(chunks).toString("utf8"));
  } catch {
    throw new Error("INVALID_JSON");
  }
}

function imagePayload(dataUrl: string) {
  const encoded = dataUrl.slice("data:image/jpeg;base64,".length);
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(encoded)) throw new Error("INVALID_IMAGE");

  const bytes = Buffer.from(encoded, "base64");
  if (!bytes.length || bytes.length > maxImageBytes) throw new Error("INVALID_IMAGE");
  return encoded;
}

async function askOllama(
  question: string,
  image: string,
  detail?: string
): Promise<z.infer<typeof Guidance>> {
  let result: Response;
  try {
    result = await fetch(`${ollamaUrl}/api/chat`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        model: ollamaModel,
        stream: false,
        format: "json",
        // paperlens is a hybrid reasoning model: with thinking left on it can
        // spend the whole token budget reasoning (measured: 400 tokens over
        // 147s with an empty answer). Screen answers need no chain of thought.
        think: false,
        // Keep the model resident between questions; the default idle unload
        // made every other question pay a ~53s cold start.
        keep_alive: "24h",
        // Leave room for a deeper explanation only when the question asks
        // for one. Kept tight because generation is the slow half of every
        // request on a throttled laptop GPU: at ~3 tok/s a 640-token ceiling
        // alone could mean a 3+ minute wait for a one-sentence answer.
        options: { temperature: 0.2, num_predict: 320 },
        messages: [
          {
            role: "system",
            content:
              SYSTEM_PROMPT +
              ' Reply with JSON only, no prose and no code fences. Shape: {"answer": string, "point": {"x": number, "y": number, "label": string, "radius": number} or null}. x and y are fractions of the image (0,0 top-left, 1,1 bottom-right). Only include a point when one visible location genuinely helps. When you include a point, also include "radius": how far around that point a circle should be drawn, as a fraction of the image shorter side (about 0.02 for a small button, 0.12 for a whole panel), so the circle wraps the actual element. Example: {"answer": "Select Privacy & Security.", "point": {"x": 0.24, "y": 0.38, "label": "Privacy & Security", "radius": 0.04}}',
          },
          { role: "user", content: question, images: detail ? [image, detail] : [image] },
        ],
      }),
      signal: AbortSignal.timeout(180_000),
    });
  } catch {
    throw new OllamaError(
      "ScreenSage cannot reach Ollama. Start Ollama, then pull a vision model with: ollama pull " + ollamaModel
    );
  }

  if (result.status === 404) {
    throw new OllamaError(
      "Ollama does not have the model '" + ollamaModel + "'. Install a vision model with: ollama pull " + ollamaModel
    );
  }
  if (!result.ok) {
    throw new OllamaError("Ollama could not answer right now. Try again in a moment.");
  }

  const body = (await result.json()) as { message?: { content?: string } };
  const content = body.message?.content?.trim() ?? "";
  if (!content) throw new OllamaError("The local model returned an empty answer.");

  // Local models sometimes wrap JSON in prose or code fences.
  const start = content.indexOf("{");
  const end = content.lastIndexOf("}");
  if (start >= 0 && end > start) {
    try {
      const parsed = LocalGuidance.safeParse(JSON.parse(content.slice(start, end + 1)));
      if (parsed.success) return normalizeLocal(parsed.data);
    } catch {
      // Fall through to the plain-text answer below.
    }
  }

  return {
    answer: content.slice(0, 2000),
    point: null,
  };
}

class OllamaError extends Error {}

// Local models drift from the exact schema: a label can land beside `point`
// instead of inside it, and coordinates arrive unclamped. Accept the common
// shapes, then normalise into the same Guidance the app already understands.
const LocalGuidance = z.object({
  answer: z.string().trim().min(1).max(4000),
  point: z
    .object({
      x: z.number(),
      y: z.number(),
      label: z.string().trim().max(120).optional(),
      radius: z.number().optional(),
    })
    .nullable()
    .optional(),
  label: z.string().trim().max(120).optional(),
});

function clamp01(value: number) {
  return Math.min(Math.max(value, 0), 1);
}

function normalizeLocal(parsed: z.infer<typeof LocalGuidance>): z.infer<typeof Guidance> {
  const point = parsed.point
    ? {
        x: clamp01(parsed.point.x),
        y: clamp01(parsed.point.y),
        label:
          (parsed.point.label ?? parsed.label ?? parsed.answer).trim().slice(0, 80) || "Here",
        // Local models invent radii freely; keep the drawn circle sane.
        ...(parsed.point.radius !== undefined && Number.isFinite(parsed.point.radius)
          ? { radius: Math.min(Math.max(parsed.point.radius, 0.01), 0.35) }
          : {}),
      }
    : null;
  return { answer: parsed.answer.trim().slice(0, 2000), point };
}

async function ask(request: IncomingMessage, response: ServerResponse) {
  try {
    const input = AskRequest.parse(await readJson(request));
    const image = imagePayload(input.image);
    const detail = input.detail ? imagePayload(input.detail) : undefined;
    const question =
      `${input.question}\n\n` +
      `The person is pointing at normalized image position ` +
      `(${input.focus.x.toFixed(4)}, ${input.focus.y.toFixed(4)}). ` +
      `Treat that exact location as the subject when relevant.` +
      (detail
        ? ` The second image is a high-resolution close-up of the area the ` +
          `person circled on their screen. Read fine detail from the close-up ` +
          `and use the full frame for context around it.`
        : "");

    if (provider === "ollama") {
      json(response, 200, await askOllama(question, image, detail));
      return;
    }

    const message = await anthropic().beta.messages.parse({
      model: anthropicModel,
      max_tokens: 1200,
      output_config: {
        effort: "low",
        format: zodOutputFormat(Guidance),
      },
      system:
        SYSTEM_PROMPT +
        " If one visible location would help, return a normalized point at its center with a short original label. " +
        "When you return a point, also include `radius`: how far around that point the circle should be drawn, as a fraction of the image's shorter side (about 0.02 for a small button, 0.12 for a whole panel), so the circle wraps the actual element. Otherwise return null.",
      messages: [
        {
          role: "user",
          content: [
            {
              type: "image",
              source: { type: "base64", media_type: "image/jpeg", data: image },
            },
            ...(detail
              ? [
                  {
                    type: "image" as const,
                    source: {
                      type: "base64" as const,
                      media_type: "image/jpeg" as const,
                      data: detail,
                    },
                  },
                ]
              : []),
            { type: "text", text: question },
          ],
        },
      ],
    });

    if (message.stop_reason === "refusal") {
      json(response, 502, { error: "The assistant could not answer this request." });
      return;
    }

    if (!message.parsed_output) {
      json(response, 502, { error: "The assistant returned an unreadable answer." });
      return;
    }

    json(response, 200, message.parsed_output);
  } catch (error) {
    if (error instanceof z.ZodError) {
      json(response, 400, { error: "Add a short question and share a valid screen frame." });
    } else if (error instanceof Error && error.message === "BODY_TOO_LARGE") {
      json(response, 413, { error: "That screen frame is too large. Try sharing a smaller window." });
    } else if (error instanceof Error && error.message === "INVALID_JSON") {
      json(response, 400, { error: "The request could not be read." });
    } else if (error instanceof Error && error.message === "INVALID_IMAGE") {
      json(response, 400, { error: "The shared frame is invalid or too large." });
    } else if (error instanceof Anthropic.AuthenticationError) {
      json(response, 503, { error: "ScreenSage needs a valid Anthropic credential on the server." });
    } else if (error instanceof Anthropic.RateLimitError) {
      json(response, 429, { error: "The assistant is busy. Wait a moment and try again." });
    } else if (error instanceof Anthropic.BadRequestError) {
      console.error("Anthropic rejected the request:", error.message);
      json(response, 502, { error: "The assistant could not read this frame." });
    } else if (error instanceof Anthropic.APIConnectionError) {
      json(response, 502, { error: "The assistant service is temporarily unreachable." });
    } else if (error instanceof OllamaError) {
      json(response, 503, { error: error.message });
    } else if (
      error instanceof Error &&
      /Could not resolve authentication method/i.test(error.message)
    ) {
      json(response, 503, {
        error: "ScreenSage has no Anthropic credential. Set ANTHROPIC_API_KEY in .env and restart the server.",
      });
    } else {
      console.error(error);
      json(response, 500, { error: "Something went wrong while reading the screen." });
    }
  }
}

async function serveFile(response: ServerResponse, file: string) {
  try {
    const body = await readFile(join(publicDir, file));
    response.writeHead(200, {
      "content-type": mimeTypes[extname(file)] || "application/octet-stream",
      "cache-control": file === "index.html" ? "no-cache" : "public, max-age=3600",
      "x-content-type-options": "nosniff",
      "content-security-policy":
        "default-src 'self'; img-src 'self' data: blob:; media-src 'self' blob:; connect-src 'self'; script-src 'self'; style-src 'self'; base-uri 'none'; frame-ancestors 'none'",
      "referrer-policy": "no-referrer",
    });
    response.end(body);
  } catch {
    json(response, 404, { error: "Not found." });
  }
}

// Cloudflare Worker proxy routes
async function handleChat(request: IncomingMessage, response: ServerResponse) {
  let body = "";
  for await (const chunk of request) {
    body += chunk.toString();
  }

  const personMessage = JSON.parse(body);

  // Use the Anthropic SDK directly for local development
  // In production, this would forward to the Cloudflare Worker
  try {
    const anthropic = new Anthropic({ apiKey: "" }); // Would get from env

    const response2 = await anthropic.messages.create({
      model: "claude-opus-5-5",
      max_tokens: 1200,
      system:
        "You are ScreenSage, a concise screen guide. Answer only from the supplied frame and the person's question. If one visible location would help, return a normalized point at its center with a short original label. Otherwise return null. Never claim to click, type, or perform actions. If the frame does not contain enough evidence, say what the person should share or clarify.",
      messages: [
        {
          role: "user",
          content: [
            {
              type: "text",
              text: personMessage.question,
            },
          ],
        },
      ],
      stream: true,
    });

    // Send SSE response
    response.writeHead(200, {
      "Content-Type": "text/event-stream",
      "Cache-Control": "no-cache",
      "Connection": "keep-alive",
    });

    // Stream the response chunks
    // Note: In a full implementation, we'd pipe the response.body
    // For now, send initial marker
    response.end(`data: ${JSON.stringify({ type: "start" })}\n\n`);
  } catch (error) {
    json(response, 502, { error: "The assistant could not answer this request." });
  }
}

async function handleTTS(request: IncomingMessage, response: ServerResponse) {
  let body = "";
  for await (const chunk of request) {
    body += chunk.toString();
  }

  const { text, voiceId } = JSON.parse(body);

  // In production, this would call the Cloudflare Worker
  // For local development, we'll return a simple acknowledgment
  // The actual TTS would be handled by the macOS app using AVFoundation
  const responseData = {
    type: "tts",
    text,
    voiceId: voiceId || "default",
    note: "TTS handled locally by macOS app - Cloudflare Worker integration pending",
  };

  json(response, 200, responseData);
}

async function handleTranscribeToken(request: IncomingMessage, response: ServerResponse) {
  let body = "";
  for await (const chunk of request) {
    body += chunk.toString();
  }

  const { speakerId } = JSON.parse(body);
  const speakerIdParam = speakerId || "speaker_1";

  // In production, this would call the Cloudflare Worker API
  // For local dev, return a token structure
  const tokenData = {
    token: "dummy-assemblyai-token-" + speakerIdParam,
    expires: Date.now() + 3600000,
    speakerId: speakerIdParam,
  };

  json(response, 200, tokenData);
}

async function modelIsReady() {
  if (provider === "anthropic") return true;
  try {
    const result = await fetch(`${ollamaUrl}/api/tags`, { signal: AbortSignal.timeout(2_000) });
    if (!result.ok) return false;
    const body = (await result.json()) as { models?: Array<{ name?: string; model?: string }> };
    return body.models?.some(({ name, model }) => name === ollamaModel || model === ollamaModel) ?? false;
  } catch {
    return false;
  }
}

const server = createServer(async (request, response) => {
  const url = new URL(request.url || "/", `http://${request.headers.host || "localhost"}`);
  const staticFile = staticFiles[url.pathname];

  if (request.method === "GET" && url.pathname === "/health") {
    const ready = await modelIsReady();
    json(response, ready ? 200 : 503, {
      ok: ready,
      provider,
      model: provider === "ollama" ? ollamaModel : anthropicModel,
    });
  } else if (request.method === "POST" && url.pathname === "/api/ask") {
    await ask(request, response);
  } else if (request.method === "GET" && staticFile) {
    await serveFile(response, staticFile);
  } else if (request.method === "GET" && ["/", "/app", "/settings", "/design"].includes(url.pathname)) {
    await serveFile(response, "index.html");
  } else if (request.method === "GET" && url.pathname === "/.well-known/agent") {
    // Agent metadata endpoint
    json(response, 200, {
      name: "ScreenSage",
      version: "0.1.0",
      description: "AI assistant that sees your screen and guides you",
    });
  } else if (request.method === "POST" && url.pathname === "/chat") {
    await handleChat(request, response);
  } else if (request.method === "POST" && url.pathname === "/tts") {
    await handleTTS(request, response);
  } else if (request.method === "POST" && url.pathname === "/transcribe-token") {
    await handleTranscribeToken(request, response);
  } else {
    json(response, 404, { error: "Not found." });
  }
});

server.listen(port, () => {
  console.log(`ScreenSage is ready at http://localhost:${port}`);
  if (provider === "ollama") void warmUpOllama();
});

// Load the local model once at boot so the first question does not pay the
// ~53s cold-start (model load + one-time kernel compile) on the spot.
async function warmUpOllama() {
  try {
    const started = Date.now();
    const result = await fetch(`${ollamaUrl}/api/generate`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        model: ollamaModel,
        prompt: "ok",
        stream: false,
        think: false,
        keep_alive: "24h",
        options: { num_predict: 1 },
      }),
      signal: AbortSignal.timeout(120_000),
    });
    if (result.ok) {
      console.log(`Local model ready in ${((Date.now() - started) / 1000).toFixed(1)}s`);
    }
  } catch {
    // Not fatal: the first question will simply warm the model itself.
  }
}
