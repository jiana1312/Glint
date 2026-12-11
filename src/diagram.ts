import { newId, now, type Diagram, writeDiagram } from "./workspace.js";
import { completeText, extractJson } from "./model.js";

const DIAGRAM_SYSTEM = `you draw diagrams as svg for a notes app called glint.

rules:
- reply with one complete <svg> element and nothing else: no prose, no markdown, no code fences, no xml declaration.
- always include a viewBox="0 0 800 600" and width="800" height="600".
- use only these shapes: rect, circle, ellipse, line, path, polyline, polygon, text, marker, defs, g.
- use stroke="#1f2937" stroke-width="2" fill="#ffffff" by default; use fill="#4354c5" for the emphasized element and "#f59e0b" for a second accent.
- font-family="ui-sans-serif, system-ui, sans-serif" font-size="16" fill="#111827" on every text element. keep labels short enough to fit their box.
- add arrowheads with a <defs><marker> and reference them from line/path markers.
- lay elements out on a readable grid with at least 40px of padding from every edge. never overlap text.
- no animation, no script, no external images, no css, no style blocks.
- if the request is not something that can be drawn, still draw the closest useful structure instead of refusing.`;

// Reject anything that could execute or reach outside the page before the SVG
// is stored or ever served back to the browser.
export function sanitizeSvg(raw: string): { svg: string; width: number; height: number } {
  const trimmed = raw.trim();
  const withoutDeclaration = trimmed.replace(/<\?xml[\s\S]*?\?>/i, "").trim();
  const start = withoutDeclaration.toLowerCase().indexOf("<svg");
  if (start < 0) throw new Error("The model did not return an SVG.");
  let svg = withoutDeclaration.slice(start);
  if (!svg.toLowerCase().includes("</svg>")) svg += "</svg>";

  const forbidden = [/<script/i, /javascript:/i, /\son[a-z]+\s*=/i, /<foreignObject/i, /<!entity/i, /url\s*\(/i];
  for (const pattern of forbidden) {
    if (pattern.test(svg)) throw new Error("The generated diagram was rejected by the SVG safety check.");
  }

  const viewBox = svg.match(/viewBox\s*=\s*"([^"]+)"/i)?.[1]?.trim().split(/[\s,]+/).map(Number);
  const width = Number(svg.match(/\swidth\s*=\s*"(\d+(?:\.\d+)?)"/i)?.[1]) || (viewBox?.[2] ?? 800);
  const height = Number(svg.match(/\sheight\s*=\s*"(\d+(?:\.\d+)?)"/i)?.[1]) || (viewBox?.[3] ?? 600);
  const normalized = /width\s*=\s*"/i.test(svg)
    ? svg
    : svg.replace(/^<svg/i, '<svg width="800" height="600"');

  return { svg: normalized, width: Math.round(width) || 800, height: Math.round(height) || 600 };
}

export interface DiagramInput {
  prompt: string;
  title?: string;
  noteId?: string | null;
}

export async function textToDiagram(input: DiagramInput): Promise<Diagram> {
  const description = input.prompt.trim().slice(0, 2000);
  const raw = await completeText(
    DIAGRAM_SYSTEM,
    `draw this as an svg diagram: ${description}\n\ntitle: ${input.title?.trim() || description.slice(0, 60)}`,
    { maxTokens: 4000, temperature: 0.3 },
  );

  // Accept either a bare SVG or a JSON wrapper carrying a caption.
  let svgText = raw.trim();
  let caption = "";
  if (svgText.startsWith("{")) {
    try {
      const parsed = JSON.parse(extractJson(svgText)) as { svg?: string; caption?: string };
      if (parsed.svg) {
        svgText = parsed.svg;
        caption = parsed.caption || "";
      }
    } catch {
      // Not JSON; treat the raw text as the SVG candidate.
    }
  }

  const { svg, width, height } = sanitizeSvg(svgText);
  const id = newId("diagram");
  const diagram: Diagram = {
    id,
    noteId: input.noteId ?? null,
    title: (input.title?.trim() || caption || description.slice(0, 80)).slice(0, 200),
    prompt: description,
    createdAt: now(),
    svgFile: `diagrams/${id}.svg`,
    width,
    height,
  };
  return writeDiagram(diagram, svg);
}