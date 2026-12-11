import { readFile, writeFile } from "node:fs/promises";
import { resolve } from "node:path";

const root = resolve(process.argv[2] || ".");
const input = resolve(root, "graphify-out/graph.json");
const output = resolve(root, "graphify-out/architecture.json");
const graph = JSON.parse(await readFile(input, "utf8"));
const nodesById = new Map(graph.nodes.map((node) => [node.id, node]));
const structuralRelations = new Set(["contains", "method", "references", "implements", "inherits"]);

const removals = {
  selfLoops: 0,
  unresolvedSymbols: 0,
  sameFileStructure: 0,
};

const links = graph.links.filter((link) => {
  if (link.source === link.target) {
    removals.selfLoops += 1;
    return false;
  }

  const source = nodesById.get(link.source);
  const target = nodesById.get(link.target);
  if (!source?.source_file || !target?.source_file) {
    removals.unresolvedSymbols += 1;
    return false;
  }

  if (source.source_file === target.source_file && structuralRelations.has(link.relation)) {
    removals.sameFileStructure += 1;
    return false;
  }

  return true;
});

const connected = new Set(links.flatMap((link) => [link.source, link.target]));
const nodes = graph.nodes.filter((node) => connected.has(node.id));
const curated = {
  ...graph,
  graph: {
    ...graph.graph,
    view: "architecture",
    source_graph: "graph.json",
    filters: [
      "self-loop extractor artifacts",
      "unresolved framework and primitive symbols",
      "same-file membership and type-reference edges",
    ],
    removals,
  },
  nodes,
  links,
};

await writeFile(output, `${JSON.stringify(curated)}\n`, "utf8");
console.log(`Architecture graph: ${nodes.length} nodes, ${links.length} edges`);
console.log(`Removed: ${removals.selfLoops} self-loops, ${removals.unresolvedSymbols} unresolved-symbol edges, ${removals.sameFileStructure} same-file structural edges`);
