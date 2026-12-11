import { execFile } from "node:child_process";
import { mkdtemp, readFile, readdir, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import { workspaceRoot } from "./workspace.js";

const run = promisify(execFile);

export class TranscribeError extends Error {}

export interface Segment {
  start: number;
  end: number;
  text: string;
}

export interface TranscribeResult {
  engine: string;
  model: string;
  segments: Segment[];
}

function which(binary: string): Promise<string | null> {
  return run("which", [binary])
    .then(({ stdout }) => stdout.trim() || null)
    .catch(() => null);
}

export function whisperBinary(): Promise<string | null> {
  const configured = process.env.WHISPER_BIN?.trim();
  if (configured) return Promise.resolve(configured);
  return which("whisper-cli").then((found) => found || which("whisper-cpp"));
}

export async function whisperModel(): Promise<string | null> {
  const configured = process.env.WHISPER_MODEL?.trim();
  if (configured) return configured;
  try {
    const entries = await readdir(join(workspaceRoot(), "models"));
    const models = entries.filter((name) => name.startsWith("ggml-") && name.endsWith(".bin")).sort();
    const preferred = models.find((name) => name.includes("small.en")) || models[0];
    return preferred ? join(workspaceRoot(), "models", preferred) : null;
  } catch {
    return null;
  }
}

export async function transcribeStatus(): Promise<{ ready: boolean; engine: string; model: string; error: string | null }> {
  const [binary, model] = await Promise.all([whisperBinary(), whisperModel()]);
  if (!binary) return { ready: false, engine: "whisper.cpp", model: "", error: "whisper-cli is not installed (brew install whisper-cpp)." };
  if (!model) return { ready: false, engine: "whisper.cpp", model: "", error: "No GGML model found in glint/models." };
  return { ready: true, engine: "whisper.cpp", model: model.split("/").pop() || model, error: null };
}

function timestamp(text: string): number {
  // whisper.cpp emits "00:01:02,500" (or "." before older versions).
  const match = text.match(/(\d+):(\d+):(\d+)[.,](\d+)/);
  if (!match) return 0;
  const [, hours = "0", minutes = "0", seconds = "0", millis = "0"] = match;
  return Number(hours) * 3_600_000 + Number(minutes) * 60_000 + Number(seconds) * 1_000 + Number(millis);
}

// Convert any recorded audio to the 16 kHz mono WAV whisper.cpp expects, then
// run the local model and return segments with millisecond offsets. The
// offsets are what let lecture notes and canvas strokes sync to the audio.
export async function transcribeAudio(audioPath: string): Promise<TranscribeResult> {
  const status = await transcribeStatus();
  if (!status.ready) throw new TranscribeError(status.error || "Transcription is not available.");

  const binary = (await whisperBinary()) as string;
  const model = (await whisperModel()) as string;
  const workDir = await mkdtemp(join(tmpdir(), "glint-transcribe-"));
  const wavPath = join(workDir, "audio.wav");
  const outBase = join(workDir, "transcript");

  try {
    await run("ffmpeg", ["-y", "-loglevel", "error", "-i", audioPath, "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", wavPath], {
      timeout: 10 * 60_000,
      maxBuffer: 8 * 1024 * 1024,
    });
    await run(binary, ["-m", model, "-f", wavPath, "-of", outBase, "-oj", "-np"], {
      timeout: 30 * 60_000,
      maxBuffer: 8 * 1024 * 1024,
    });

    const parsed = JSON.parse(await readFile(`${outBase}.json`, "utf8")) as {
      transcription?: Array<{ offsets?: { from?: number; to?: number }; timestamps?: { from?: string; to?: string }; text?: string }>;
    };

    const segments: Segment[] = (parsed.transcription || [])
      .map((entry) => {
        const text = (entry.text || "").trim();
        const start = entry.offsets?.from ?? timestamp(entry.timestamps?.from || "00:00:00,000");
        const end = entry.offsets?.to ?? timestamp(entry.timestamps?.to || "00:00:00,000");
        return { start: Math.max(0, start) / 1000, end: Math.max(0, end) / 1000, text };
      })
      .filter((segment) => segment.text.length > 0);

    if (!segments.length) throw new TranscribeError("No speech was detected in that recording.");
    return { engine: "whisper.cpp", model: model.split("/").pop() || model, segments };
  } catch (error) {
    if (error instanceof TranscribeError) throw error;
    const detail = (error as { stderr?: string }).stderr?.trim();
    throw new TranscribeError(detail ? detail.slice(0, 300) : `Transcription failed: ${(error as Error).message}`);
  } finally {
    await rm(workDir, { recursive: true, force: true }).catch(() => undefined);
  }
}
