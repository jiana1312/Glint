/*
 * Cloudflare Worker for Clicky/ScreenSage
 * Proxies API calls to Anthropic, AssemblyAI, and ElevenLabs
 * so keys never ship in the app binary.
 */

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    const path = url.pathname;

    // /chat - Claude streaming chat
    if (path === "/chat") {
      return handleChat(request, env);
    }

    // /tts - ElevenLabs text-to-speech
    if (path === "/tts") {
      return handleTTS(request, env);
    }

    // /transcribe-token - AssemblyAI token endpoint
    if (path === "/transcribe-token") {
      return handleTranscribeToken(request, env);
    }

    // Default 404
    return new Response("Not found", { status: 404 });
  },
};

async function handleChat(request: Request, env): Promise<Response> {
  const url = new URL(request.url);
  const personMessage = await request.json();

  // Forward to Anthropic
  const anthropic = new (await import("@anthropic-ai/sdk")).Anthropic({
    apiKey: env.ANTHROPIC_API_KEY,
  });

  const response = await anthropic.messages.create({
    model: "claude-opus-5-5",
    max_tokens: 1200,
    betas: ["server-side-fallback-2026-07-01"],
    fallbacks: "default",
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

  // Stream the response back
  const stream = new TransformStream();
  const writer = stream.writable.getWriter();
  const reader = stream.readable.getReader();

  // Push chunks as they come in
  response.body!.pipeTo(writer).catch(() => {});

  return new Response(stream.readable, {
    headers: {
      "Content-Type": "text/event-stream",
      "Cache-Control": "no-cache",
      "Connection": "keep-alive",
    },
  });
}

async function handleTTS(request: Request, env): Promise<Response> {
  const url = new URL(request.url);
  const { text, voiceId } = await request.json();

  const ElevenLabs = await import("elevenlabs-node");

  const client = new ElevenLabs.ElevenLabsClient({
    apiKey: env.ELEVENLABS_API_KEY,
    voiceId: voiceId || "pNInz6obldV8uSQMn2lD", // default voice
  });

  const audio = await client.textToSpeech.convert({
    text,
    model_id: "eleven_flash_v2_5",
    voice_settings: {
      stability: 0.5,
      similarity_boost: 0.5,
    },
  });

  const buffer = Buffer.from(audio, "binary");
  return new Response(buffer, {
    headers: {
      "Content-Type": "audio/mpeg",
      "Content-Length": buffer.length,
    },
  });
}

async function handleTranscribeToken(request: Request, env): Promise<Response> {
  // Generate an AssemblyAI token for real-time streaming transcription
  const body = await request.json();
  const speakerId = body.speakerId || "speaker_1";

  const response = await fetch(
    `https://api.assemblyai.com/v2/realtime/token`,
    {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "authorization": env.ASSEMBLYAI_API_KEY,
      },
      body: JSON.stringify({
        name: speakerId,
        expires_in_seconds: 3600,
      }),
    }
  );

  const data = await response.json();
  return new Response(JSON.stringify(data), {
    headers: {
      "Content-Type": "application/json",
    },
  });
}