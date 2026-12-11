import { existsSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));

let loaded = false;

// Load `.env` once, before any configuration is read, so keys placed there are
// never silently ignored. Guarded because the server and the Glint feature
// modules both import this file.
export function loadEnv(): void {
  if (loaded) return;
  loaded = true;
  const envFile = join(root, ".env");
  if (existsSync(envFile)) process.loadEnvFile(envFile);
}

export const projectRoot = root;