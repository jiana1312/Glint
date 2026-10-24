import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { readFile } from "node:fs/promises";
import { extname, join } from "node:path";
import { fileURLToPath } from "node:url";
import Anthropic from "@anthropic-ai/sdk";
import { zodOutputFormat } from "@anthropic-ai/sdk/helpers/zod";
import { z } from "zod";

const root = fileURLToPath(new URL("../", import.meta.url));
const publicDir = join(root, "public");
const port = Number(process.env.PORT || 3000);
const maxBodyBytes = 7 * 1024 * 1024;
const maxImageBytes = 5 * 1024 * 1024;

const client = new Anthropic();

const AskRequest = z.object({
  question: z.string().trim().min(1).max(1000),
  image: z.string().startsWith("data:image/jpeg;base64,"),
});

const Guidance = z.object({
  answer: z.string().trim().min(1).max(2000),
  point: z
    .object({
      x: z.number().min(0).max(1),
      y: z.number().min(0).max(1),
      label: z.string().trim().min(1).max(80),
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

async function ask(request: IncomingMessage, response: ServerResponse) {
  try {
    const input = AskRequest.parse(await readJson(request));
    const image = imagePayload(input.image);

    const message = await client.beta.messages.parse({
      model: "claude-opus-5-5",
      max_tokens: 1200,
      betas: ["server-side-fallback-2026-07-01"],
      fallbacks: "default",
      output_config: {
        effort: "low",
        format: zodOutputFormat(Guidance),
      },
      system:
        "You are ScreenSage, a concise screen guide. Answer only from the supplied frame and the person's question. If one visible location would help, return a normalized point at its center with a short original label. Otherwise return null. Never claim to click, type, or perform actions. If the frame does not contain enough evidence, say what the person should share or clarify.",
      messages: [
        {
          role: "user",
          content: [
            {
              type: "image",
              source: { type: "base64", media_type: "image/jpeg", data: image },
            },
            { type: "text", text: input.question },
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

const server = createServer(async (request, response) => {
  const url = new URL(request.url || "/", `http://${request.headers.host || "localhost"}`);
  const staticFile = staticFiles[url.pathname];

  if (request.method === "GET" && url.pathname === "/health") {
    json(response, 200, { ok: true });
  } else if (request.method === "POST" && url.pathname === "/api/ask") {
    await ask(request, response);
  } else if (request.method === "GET" && staticFile) {
    await serveFile(response, staticFile);
  } else if (request.method === "GET" && ["/", "/app", "/settings", "/design"].includes(url.pathname)) {
    await serveFile(response, "index.html");
  } else {
    json(response, 404, { error: "Not found." });
  }
});

server.listen(port, () => {
  console.log(`ScreenSage is ready at http://localhost:${port}`);
});
