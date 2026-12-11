type Env = { ANTHROPIC_API_KEY: string; USAGE_GATE: any; ROUTINE_MODEL?: string; ADVANCED_MODEL?: string; DAILY_TOKEN_BUDGET?: string; KILL_SWITCH?: string; PRO_DEVICE_HASHES?: string; ALERT_WEBHOOK?: string; LICENSE_ADMIN_SECRET?: string };
const SYSTEM = "You are Glint, a Socratic screen tutor. Never reveal the direct answer, final result, completed solution, finished code, or exact response to submit. Give one observation and one focused question or small hint. Continue one step at a time until the learner resolves the lesson.";
const plans = {
  free: { fiveHour: 3, daily: 5, turns: 8, screenshots: 3, lessonOutput: 4_000, dailyTokens: 25_000 },
  pro: { fiveHour: 15, daily: 30, turns: 20, screenshots: 8, lessonOutput: 12_000, dailyTokens: 250_000 },
} as const;
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" } });

async function hash(value: string) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}
function validId(value: string, min: number) { return new RegExp(`^[A-Za-z0-9_-]{${min},128}$`).test(value); }
function resetAtUtc(now = Date.now()) {
  const date = new Date(now);
  return new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate() + 1)).toISOString();
}
async function gate(env: Env, name: string, payload: unknown) {
  return env.USAGE_GATE.get(env.USAGE_GATE.idFromName(name)).fetch("https://usage.internal", { method: "POST", body: JSON.stringify(payload) });
}
function route(question: string, described: boolean, degraded: boolean) {
  if (degraded || described || /^(i tried|done|yes|no|correct|is this right|what next)/i.test(question)) return "routine";
  return /diagram|debug|derive|prove|compare|why|multi.?step|architecture/i.test(question) ? "advanced" : "routine";
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (request.method === "GET" && url.pathname === "/health") return json({ ok: env.KILL_SWITCH !== "on" });
    if (request.method === "POST" && url.pathname === "/license/issue") {
      if (!env.LICENSE_ADMIN_SECRET || request.headers.get("authorization") !== `Bearer ${env.LICENSE_ADMIN_SECRET}`) return json({ error: "Not authorized." }, 401);
      const body: any = await request.json();
      const username = String(body.username || "").trim().toLowerCase();
      if (!/^[a-z0-9_.-]{3,32}$/.test(username)) return json({ error: "Use a 3–32 character username with letters, numbers, dots, dashes, or underscores." }, 400);
      const code = `glint_pro_${crypto.randomUUID().replaceAll("-", "")}`;
      const keyHash = await hash(code);
      const expiresAt = Date.now() + 35 * 24 * 60 * 60 * 1_000;
      await gate(env, `user:${await hash(username)}`, { type: "user_issue", username, keyHash, expiresAt });
      return json({ username, code, expiresAt: new Date(expiresAt).toISOString() }, 201);
    }
    if (request.method === "POST" && url.pathname === "/license/redeem") {
      const deviceToken = request.headers.get("x-glint-device") || "";
      if (!validId(deviceToken, 16)) return json({ error: "Invalid anonymous device token." }, 400);
      const body: any = await request.json();
      const username = String(body.username || "").trim().toLowerCase();
      const code = String(body.code || "").trim().toLowerCase();
      if (!/^[a-z0-9_.-]{3,32}$/.test(username) || !/^glint_pro_[a-f0-9]{32}$/.test(code)) return json({ error: "That username or Pro key is invalid." }, 400);
      const deviceHash = await hash(deviceToken);
      const keyHash = await hash(code);
      const redeemed = await gate(env, `user:${await hash(username)}`, { type: "user_redeem", keyHash, deviceHash, now: Date.now() });
      const result: any = await redeemed.json();
      if (!redeemed.ok) return json(result, redeemed.status);
      await gate(env, `entitlement:${deviceHash}`, { type: "entitlement", active: true, username, expiresAt: result.expiresAt });
      return json({ active: true, username, expiresAt: result.expiresAt });
    }
    if (request.method === "GET" && url.pathname === "/license/status") {
      const deviceToken = request.headers.get("x-glint-device") || "";
      if (!validId(deviceToken, 16)) return json({ error: "Invalid anonymous device token." }, 400);
      const deviceHash = await hash(deviceToken);
      const entitlementResponse = await gate(env, `entitlement:${deviceHash}`, { type: "entitlement_status" });
      return json(await entitlementResponse.json());
    }
    if (request.method === "GET" && url.pathname === "/usage") {
      const deviceToken = request.headers.get("x-glint-device") || "";
      if (!validId(deviceToken, 16)) return json({ error: "Invalid anonymous device token." }, 400);
      const deviceHash = await hash(deviceToken);
      const entitlement: any = await (await gate(env, `entitlement:${deviceHash}`, { type: "entitlement_status" })).json();
      const plan = entitlement.active ? "pro" : "free";
      return gate(env, `device:${deviceHash}`, { type: "usage_status", now: Date.now(), plan, limits: plans[plan] });
    }
    if (request.method !== "POST" || url.pathname !== "/chat") return new Response("Not found", { status: 404 });
    if (env.KILL_SWITCH === "on") return json({ error: "Hosted tutoring is paused. Your offline library still works." }, 503);

    const deviceToken = request.headers.get("x-glint-device") || "";
    const lessonId = request.headers.get("x-glint-lesson") || "";
    if (!validId(deviceToken, 16) || !validId(lessonId, 8)) return json({ error: "Invalid anonymous device or lesson token." }, 400);
    const body: any = await request.json();
    const question = String(body.question || "").trim().slice(0, 1_000);
    const image = typeof body.image === "string" && body.image.startsWith("data:image/jpeg;base64,") ? body.image : null;
    const description = String(body.imageDescription || "").trim().slice(0, 4_000);
    if (!question || (!image && !description)) return json({ error: "Add a question and screen context." }, 400);

    const deviceHash = await hash(deviceToken);
    const proHashes = new Set((env.PRO_DEVICE_HASHES || "").split(",").map((item) => item.trim()).filter(Boolean));
    const entitlementResponse = await gate(env, `entitlement:${deviceHash}`, { type: "entitlement_status" });
    const entitlement: any = await entitlementResponse.json();
    const plan = entitlement.active || proHashes.has(deviceHash) ? "pro" : "free";
    const now = Date.now();
    const ipHash = await hash(request.headers.get("CF-Connecting-IP") || "unknown");
    if (!(await gate(env, `ip:${ipHash}`, { type: "ip", now, limit: 30 })).ok) return json({ error: "Too many requests. Wait a moment and try again." }, 429);

    const admitted = await gate(env, `device:${deviceHash}`, { type: "admit", now, plan, lessonId, limits: plans[plan] });
    const admission: any = await admitted.json();
    if (!admitted.ok) return json({ ...admission, code: "USAGE_LIMIT" }, 429);

    const maxOutput = plan === "pro" ? 1_200 : 900;
    const estimatedInput = Math.ceil((question.length + description.length) / 4) + (image ? 1_600 : 0);
    const budgetResponse = await gate(env, "global", { type: "budget", now, reserve: estimatedInput + maxOutput, limit: Number(env.DAILY_TOKEN_BUDGET || 10_000_000) });
    const budget: any = await budgetResponse.json();
    if (budget.alert && env.ALERT_WEBHOOK) {
      await fetch(env.ALERT_WEBHOOK, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ event: "glint_daily_budget", percent: budget.alert, day: new Date(now).toISOString().slice(0, 10) }) });
    }
    if (!budgetResponse.ok) return json({ error: "Hosted tutoring is in cost-protection mode. Your offline library still works.", resetAt: resetAtUtc(now) }, 503);

    const degraded = Boolean(budget.degraded || admission.degraded);
    const modelRoute = route(question, Boolean(description), degraded);
    const model = modelRoute === "advanced" ? (env.ADVANCED_MODEL || "claude-sonnet-4-5") : (env.ROUTINE_MODEL || "claude-haiku-4-5");
    const content: any[] = [];
    if (image && !degraded) content.push({ type: "image", source: { type: "base64", media_type: "image/jpeg", data: image.split(",", 2)[1] } });
    content.push({ type: "text", text: `${description ? `screen description: ${description}\n` : ""}question: ${question}` });
    const providerResponse = await fetch("https://api.anthropic.com/v1/messages", {
      method: "POST",
      headers: { "content-type": "application/json", "x-api-key": env.ANTHROPIC_API_KEY, "anthropic-version": "2023-06-01" },
      body: JSON.stringify({ model, max_tokens: degraded ? 500 : maxOutput, system: [{ type: "text", text: SYSTEM, cache_control: { type: "ephemeral" } }], messages: [{ role: "user", content }] }),
    });
    if (!providerResponse.ok) return json({ error: "The tutor is temporarily unavailable." }, 502);
    const provider: any = await providerResponse.json();
    const answer = provider.content?.find((item: any) => item.type === "text")?.text;
    if (!answer) return json({ error: "The tutor returned an unreadable response." }, 502);
    await gate(env, `device:${deviceHash}`, { type: "record", now, lessonId, screenshot: Boolean(image && !degraded), inputTokens: Number(provider.usage?.input_tokens || estimatedInput), outputTokens: Number(provider.usage?.output_tokens || Math.ceil(answer.length / 4)) });
    return json({ answer, plan, route: modelRoute, degraded, usage: admission.usage });
  },
};

export class UsageGate {
  constructor(private state: any) {}
  async fetch(request: Request): Promise<Response> {
    const input: any = await request.json();
    const now = Number(input.now || Date.now());
    if (input.type === "entitlement") {
      await this.state.storage.put("entitlement", { active: Boolean(input.active), username: input.username, expiresAt: input.expiresAt, updatedAt: new Date().toISOString() });
      return json({ active: Boolean(input.active) });
    }
    if (input.type === "entitlement_status") {
      const entitlement: any = (await this.state.storage.get("entitlement")) || { active: false };
      if (entitlement.expiresAt && Date.parse(entitlement.expiresAt) <= Date.now()) entitlement.active = false;
      return json(entitlement);
    }
    if (input.type === "user_issue") {
      await this.state.storage.put("user", { username: input.username, keyHash: input.keyHash, expiresAt: new Date(input.expiresAt).toISOString(), deviceHash: null });
      return json({ issued: true, username: input.username });
    }
    if (input.type === "user_redeem") {
      const user: any = await this.state.storage.get("user");
      if (!user || user.keyHash !== input.keyHash) return json({ error: "That username or Pro key is invalid." }, 401);
      if (Date.parse(user.expiresAt) <= input.now) return json({ error: "That Pro key has expired." }, 410);
      if (user.deviceHash && user.deviceHash !== input.deviceHash) return json({ error: "That Pro key is already active on another device." }, 409);
      user.deviceHash = input.deviceHash;
      await this.state.storage.put("user", user);
      return json({ active: true, username: user.username, expiresAt: user.expiresAt });
    }
    if (input.type === "ip") {
      const recent: number[] = ((await this.state.storage.get("recent")) || []).filter((time: number) => time > now - 60_000);
      if (recent.length >= Number(input.limit)) return json({ allowed: false }, 429);
      recent.push(now); await this.state.storage.put("recent", recent); return json({ allowed: true });
    }
    if (input.type === "budget") {
      const day = new Date(now).toISOString().slice(0, 10);
      const current: any = (await this.state.storage.get("budget")) || { day, tokens: 0, alert: 0 };
      if (current.day !== day) Object.assign(current, { day, tokens: 0, alert: 0 });
      current.alert ||= 0;
      if (current.tokens + input.reserve > input.limit) {
        const alert = current.alert < 100 ? 100 : null;
        current.alert = 100; await this.state.storage.put("budget", current);
        return json({ allowed: false, alert }, 429);
      }
      current.tokens += input.reserve; await this.state.storage.put("budget", current);
      const percent = current.tokens / input.limit * 100;
      const threshold = percent >= 80 ? 80 : percent >= 50 ? 50 : 0;
      const alert = threshold > current.alert ? threshold : null;
      if (alert) { current.alert = alert; await this.state.storage.put("budget", current); }
      return json({ allowed: true, degraded: percent >= 80, alert });
    }
    const usage: any = (await this.state.storage.get("usage")) || { starts: [], day: "", dailyLessons: 0, dailyTokens: 0, lessons: {} };
    const day = new Date(now).toISOString().slice(0, 10);
    usage.starts = usage.starts.filter((time: number) => time > now - 5 * 60 * 60 * 1_000);
    if (usage.day !== day) Object.assign(usage, { day, dailyLessons: 0, dailyTokens: 0 });
    if (input.type === "usage_status") return json({ plan: input.plan, fiveHour: { used: usage.starts.length, limit: input.limits.fiveHour }, daily: { used: usage.dailyLessons, limit: input.limits.daily, resetAt: resetAtUtc(now) }, tokens: { used: usage.dailyTokens, limit: input.limits.dailyTokens }, weekly: null });
    if (input.type === "record") {
      if (usage.lessons[input.lessonId]) {
        usage.lessons[input.lessonId].turns += 1;
        usage.lessons[input.lessonId].screenshots += input.screenshot ? 1 : 0;
        usage.lessons[input.lessonId].outputTokens += Math.max(0, input.outputTokens || 0);
        usage.dailyTokens += Math.max(0, input.inputTokens || 0) + Math.max(0, input.outputTokens || 0);
        await this.state.storage.put("usage", usage);
      }
      return json({ recorded: Boolean(usage.lessons[input.lessonId]) });
    }
    const limits = input.limits;
    const status = () => ({ plan: input.plan, fiveHour: { used: usage.starts.length, limit: limits.fiveHour }, daily: { used: usage.dailyLessons, limit: limits.daily, resetAt: resetAtUtc(now) }, tokens: { used: usage.dailyTokens, limit: limits.dailyTokens }, weekly: null });
    if (usage.lessons[input.lessonId]) {
      const lesson = usage.lessons[input.lessonId];
      const degraded = lesson.turns >= limits.turns || lesson.screenshots >= limits.screenshots || lesson.outputTokens >= limits.lessonOutput;
      return json({ allowed: true, degraded, usage: status() });
    }
    if (usage.starts.length >= limits.fiveHour) return json({ error: "You have reached your 5-hour lesson allowance. Your saved work remains available.", resetAt: new Date(usage.starts[0] + 5 * 60 * 60 * 1_000).toISOString(), usage: status() }, 429);
    if (usage.dailyLessons >= limits.daily || usage.dailyTokens >= limits.dailyTokens) return json({ error: "You have reached today's hosted lesson allowance. Your saved work remains available.", resetAt: resetAtUtc(now), usage: status() }, 429);
    usage.starts.push(now); usage.dailyLessons += 1; usage.lessons[input.lessonId] = { startedAt: now, turns: 0, screenshots: 0, outputTokens: 0 };
    await this.state.storage.put("usage", usage);
    return json({ allowed: true, usage: status() });
  }
}
