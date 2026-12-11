import assert from "node:assert/strict";
import test from "node:test";

test("plans use only rolling five-hour and daily lesson limits", async () => {
  const { planCatalog } = await import("../dist/plans.js");
  assert.equal(planCatalog.pro.priceInrMonthly, 2000);
  assert.equal(planCatalog.free.limits.lessonsPerFiveHours, 3);
  assert.equal(planCatalog.free.limits.lessonsPerDay, 5);
  assert.equal(planCatalog.pro.limits.lessonsPerFiveHours, 15);
  assert.equal(planCatalog.pro.limits.lessonsPerDay, 30);
  assert.equal("lessonsPerWeek" in planCatalog.free.limits, false);
});

test("an admitted lesson can finish after the new-lesson limit is reached", async () => {
  const { UsageLedger } = await import("../dist/usage.js");
  const ledger = new UsageLedger();
  const start = Date.parse("2026-11-01T00:00:00Z");
  for (const id of ["a", "b", "c"]) assert.equal(ledger.admit("device", id, "free", start).allowed, true);
  const blocked = ledger.admit("device", "d", "free", start);
  assert.equal(blocked.allowed, false);
  assert.equal(blocked.reason, "five_hour");
  assert.equal(ledger.admit("device", "a", "free", start + 1).allowed, true);
  assert.equal(ledger.admit("device", "d", "free", start + 5 * 60 * 60 * 1000 + 1).allowed, true);
});
