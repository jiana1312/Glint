import { planCatalog, type PlanId } from "./plans.js";

const fiveHoursMs = 5 * 60 * 60 * 1000;

type Lesson = {
  startedAt: number;
  turns: number;
  screenshots: number;
  outputTokens: number;
};

type DeviceUsage = {
  starts: number[];
  day: string;
  dailyLessons: number;
  dailyTokens: number;
  lessons: Map<string, Lesson>;
};

export type UsageDecision = {
  allowed: boolean;
  reason?: "five_hour" | "daily" | "tokens";
  resetAt?: string;
  usage: ReturnType<UsageLedger["status"]>;
};

function utcDay(now: number) {
  return new Date(now).toISOString().slice(0, 10);
}

function nextUtcDay(now: number) {
  const date = new Date(now);
  return new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate() + 1)).toISOString();
}

export class UsageLedger {
  private devices = new Map<string, DeviceUsage>();

  private device(id: string, now: number): DeviceUsage {
    let usage = this.devices.get(id);
    if (!usage) {
      usage = { starts: [], day: utcDay(now), dailyLessons: 0, dailyTokens: 0, lessons: new Map() };
      this.devices.set(id, usage);
    }
    usage.starts = usage.starts.filter((startedAt) => startedAt > now - fiveHoursMs);
    if (usage.day !== utcDay(now)) {
      usage.day = utcDay(now);
      usage.dailyLessons = 0;
      usage.dailyTokens = 0;
    }
    return usage;
  }

  admit(deviceId: string, lessonId: string, plan: PlanId, now = Date.now()): UsageDecision {
    const usage = this.device(deviceId, now);
    const limits = planCatalog[plan].limits;
    if (usage.lessons.has(lessonId)) return { allowed: true, usage: this.status(deviceId, plan, now) };
    if (usage.starts.length >= limits.lessonsPerFiveHours) {
      return {
        allowed: false,
        reason: "five_hour",
        resetAt: new Date(usage.starts[0]! + fiveHoursMs).toISOString(),
        usage: this.status(deviceId, plan, now),
      };
    }
    if (usage.dailyLessons >= limits.lessonsPerDay) {
      return { allowed: false, reason: "daily", resetAt: nextUtcDay(now), usage: this.status(deviceId, plan, now) };
    }
    if (usage.dailyTokens >= limits.tokensPerDay) {
      return { allowed: false, reason: "tokens", resetAt: nextUtcDay(now), usage: this.status(deviceId, plan, now) };
    }
    usage.starts.push(now);
    usage.dailyLessons += 1;
    usage.lessons.set(lessonId, { startedAt: now, turns: 0, screenshots: 0, outputTokens: 0 });
    return { allowed: true, usage: this.status(deviceId, plan, now) };
  }

  record(deviceId: string, lessonId: string, inputTokens: number, outputTokens: number, screenshot: boolean, now = Date.now()) {
    const usage = this.device(deviceId, now);
    const lesson = usage.lessons.get(lessonId);
    if (!lesson) return;
    lesson.turns += 1;
    lesson.screenshots += screenshot ? 1 : 0;
    lesson.outputTokens += Math.max(0, outputTokens);
    usage.dailyTokens += Math.max(0, inputTokens) + Math.max(0, outputTokens);
  }

  status(deviceId: string, plan: PlanId, now = Date.now()) {
    const usage = this.device(deviceId, now);
    const limits = planCatalog[plan].limits;
    return {
      plan,
      fiveHour: { used: usage.starts.length, limit: limits.lessonsPerFiveHours },
      daily: { used: usage.dailyLessons, limit: limits.lessonsPerDay, resetAt: nextUtcDay(now) },
      tokens: { used: usage.dailyTokens, limit: limits.tokensPerDay },
      weekly: null,
    };
  }
}
