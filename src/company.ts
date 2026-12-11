import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { z } from "zod";
import { completeText } from "./model.js";
import { workspaceRoot } from "./workspace.js";

const Task = z.object({
  id: z.string().regex(/^[A-Za-z0-9_-]{1,64}$/),
  title: z.string().trim().min(1).max(180),
  area: z.enum(["product", "growth", "revenue"]),
  status: z.enum(["next", "doing", "done"]),
});

const Metric = z.object({
  label: z.string().trim().min(1).max(80),
  value: z.string().trim().max(80),
});

export const CompanyState = z.object({
  focus: z.string().trim().min(1).max(240),
  tasks: z.array(Task).max(100),
  metrics: z.array(Metric).max(12),
  notes: z.string().max(8000),
  updatedAt: z.number().int().nonnegative(),
});

export type CompanyState = z.infer<typeof CompanyState>;

const initialState: CompanyState = {
  focus: "Make the Fn–Option teaching moment reliable enough for the first 20 students.",
  tasks: [
    { id: "overlay-matrix", title: "Run the overlay test matrix on real displays", area: "product", status: "next" },
    { id: "student-pilots", title: "Recruit five exam-prep students for observed pilots", area: "growth", status: "next" },
    { id: "pricing-interviews", title: "Test the ₹2,000 Pro offer in ten interviews", area: "revenue", status: "next" },
  ],
  metrics: [
    { label: "Weekly learners", value: "0" },
    { label: "Lessons completed", value: "0" },
    { label: "Pro customers", value: "0" },
  ],
  notes: "",
  updatedAt: Date.now(),
};

function companyFile(): string {
  return join(workspaceRoot(), "company.json");
}

export function isLoopbackAddress(address: string | undefined): boolean {
  return address === "127.0.0.1" || address === "::1" || address === "::ffff:127.0.0.1";
}

export async function readCompanyState(): Promise<CompanyState> {
  try {
    return CompanyState.parse(JSON.parse(await readFile(companyFile(), "utf8")));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
    await writeCompanyState(initialState);
    return initialState;
  }
}

export async function writeCompanyState(input: unknown): Promise<CompanyState> {
  const state = CompanyState.parse({ ...(input as object), updatedAt: Date.now() });
  const file = companyFile();
  const temporary = `${file}.tmp`;
  await mkdir(workspaceRoot(), { recursive: true });
  await writeFile(temporary, `${JSON.stringify(state, null, 2)}\n`, { mode: 0o600 });
  await rename(temporary, file);
  return state;
}

export async function askCompanyOperator(question: string): Promise<string> {
  const state = await readCompanyState();
  return completeText(
    "You are Glint's private company operator. Give one concrete next move, why it matters, and one measurable result. Be concise. Never claim to publish, contact people, spend money, or complete work you did not perform.",
    `Company state:\n${JSON.stringify(state)}\n\nFounder question: ${question}`,
    { maxTokens: 500, temperature: 0.3 },
  );
}
