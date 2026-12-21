import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const { scripts } = JSON.parse(readFileSync(new URL("./package.json", import.meta.url), "utf8"));

// Each `cf` run in a script, as the environment assignments written before it.
function cfRuns() {
  return Object.entries(scripts).flatMap(([name, command]) =>
    command.split("&&").flatMap((step) => {
      const words = step.trim().split(/\s+/);
      const at = words.findIndex((word) => !word.includes("="));
      return words[at] === "cf" ? [{ name, env: words.slice(0, at) }] : [];
    }),
  );
}

test("every cf run opts out of telemetry", () => {
  const runs = cfRuns();

  assert.deepEqual(runs.map(({ name }) => name), ["deploy"]);
  assert.deepEqual(
    runs.filter(({ env }) => !env.includes("CF_SEND_TELEMETRY=false")).map(({ name }) => name),
    [],
  );
});
