// Checks every string in facts.mjs against README.md, so the site never shows an install line or a
// requirement README.md no longer has. Run by `npm run build` before Astro.
import { readFileSync, realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";

const leaves = (x) => (typeof x === "string" ? [x] : Object.values(x).flatMap(leaves));

const word = (char) => /\w/.test(char ?? "");

// A whole phrase: the work line must not count as found inside the worktrees line.
function has(readme, text) {
  for (let i = readme.indexOf(text); i !== -1; i = readme.indexOf(text, i + 1)) {
    if (!word(readme[i - 1]) && !word(readme[i + text.length])) return true;
  }
  return false;
}

export function missing(readme, facts) {
  return leaves(facts).filter((text) => !has(readme, text));
}

async function main() {
  const readme = readFileSync(new URL("../README.md", import.meta.url), "utf8");
  const facts = await import("./facts.mjs");
  const lost = missing(readme, facts);
  for (const text of lost) console.error(`drift: not in README.md: ${text}`);
  if (lost.length) process.exitCode = 1;
  else console.log(`drift: ${leaves(facts).length} facts match README.md`);
}

const real = (path) => { try { return realpathSync(path); } catch { return null; } };
if (process.argv[1] && real(process.argv[1]) === fileURLToPath(import.meta.url)) await main();
