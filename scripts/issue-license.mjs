import { existsSync } from "node:fs";

if (existsSync(".env")) process.loadEnvFile(".env");
const proxy = String(process.env.GLINT_PROXY_URL || "").replace(/\/+$/, "");
const secret = process.env.LICENSE_ADMIN_SECRET;
const username = String(process.argv[2] || "").trim().toLowerCase();
if (!/^https:\/\//.test(proxy) || !secret) {
  console.error("Set GLINT_PROXY_URL and LICENSE_ADMIN_SECRET before issuing a Pro code.");
  process.exit(1);
}
if (!/^[a-z0-9_.-]{3,32}$/.test(username)) {
  console.error("Usage: npm run license:issue -- username");
  process.exit(1);
}

const response = await fetch(`${proxy}/license/issue`, {
  method: "POST",
  headers: { authorization: `Bearer ${secret}`, "content-type": "application/json" },
  body: JSON.stringify({ username }),
});
const result = await response.json();
if (!response.ok) {
  console.error(result.error || "Could not issue a Pro code.");
  process.exit(1);
}
console.log(`Username: ${result.username}\nPro key: ${result.code}\nExpires: ${result.expiresAt}`);
