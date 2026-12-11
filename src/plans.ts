import { z } from "zod";

export const PlanId = z.enum(["free", "pro"]);
export type PlanId = z.infer<typeof PlanId>;

export const planCatalog = {
  free: {
    id: "free" as const,
    name: "Free",
    priceInrMonthly: 0,
    limits: {
      lessonsPerFiveHours: 3,
      lessonsPerDay: 5,
      turnsPerLesson: 8,
      screenshotsPerLesson: 3,
      tokensPerDay: 25_000,
      outputTokensPerLesson: 4_000,
    },
  },
  pro: {
    id: "pro" as const,
    name: "Pro",
    priceInrMonthly: 2000,
    limits: {
      lessonsPerFiveHours: 15,
      lessonsPerDay: 30,
      turnsPerLesson: 20,
      screenshotsPerLesson: 8,
      tokensPerDay: 250_000,
      outputTokensPerLesson: 12_000,
    },
  },
};

export function planStatus() {
  const current = PlanId.catch("free").parse(process.env.GLINT_PLAN);
  const checkoutUrl = String(process.env.GLINT_PRO_CHECKOUT_URL || "").trim();
  const salesEmail = String(process.env.GLINT_SALES_EMAIL || "").trim();
  return {
    current,
    plans: [planCatalog.free, planCatalog.pro],
    checkoutUrl: /^https:\/\//.test(checkoutUrl) ? checkoutUrl : null,
    salesEmail: /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(salesEmail) ? salesEmail : null,
    resetPolicy: {
      fiveHour: "rolling",
      daily: "00:00 UTC",
      weekly: null,
    },
  };
}
