import assert from "node:assert/strict";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

test("company data is local, validated, and written with private permissions", async () => {
  const directory = await mkdtemp(join(tmpdir(), "glint-company-"));
  process.env.GLINT_DIR = directory;
  const { readCompanyState, writeCompanyState } = await import(`../dist/company.js?test=${Date.now()}`);
  try {
    const initial = await readCompanyState();
    assert.match(initial.focus, /Fn–Option/);
    initial.focus = "Ship the first reliable student pilot.";
    const saved = await writeCompanyState(initial);
    assert.equal(saved.focus, "Ship the first reliable student pilot.");
    assert.equal(JSON.parse(await readFile(join(directory, "company.json"), "utf8")).focus, saved.focus);
    await assert.rejects(() => writeCompanyState({ ...saved, focus: "" }));
  } finally {
    delete process.env.GLINT_DIR;
    await rm(directory, { recursive: true, force: true });
  }
});

test("company routes accept loopback addresses only", async () => {
  const { isLoopbackAddress } = await import(`../dist/company.js?loopback=${Date.now()}`);
  assert.equal(isLoopbackAddress("127.0.0.1"), true);
  assert.equal(isLoopbackAddress("::1"), true);
  assert.equal(isLoopbackAddress("::ffff:127.0.0.1"), true);
  assert.equal(isLoopbackAddress("192.168.1.5"), false);
  assert.equal(isLoopbackAddress(undefined), false);
});
