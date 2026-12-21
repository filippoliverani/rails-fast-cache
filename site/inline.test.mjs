import { test } from "node:test";
import assert from "node:assert/strict";
import { cells, html } from "./inline.mjs";

test("a code span renders as code", () => {
  assert.equal(
    html("Rails 8.1+ for `RailsFastCache::ExpireJob`"),
    "Rails 8.1+ for <code>RailsFastCache::ExpireJob</code>",
  );
});

test("characters HTML reads as markup are escaped", () => {
  assert.equal(html("a < b & c"), "a &lt; b &amp; c");
});

test("a table row splits into its trimmed cells", () => {
  assert.deepEqual(cells("| `read_multi` of 10 keys, loopback | 124 | 110 | 8.5 |"), [
    "`read_multi` of 10 keys, loopback",
    "124",
    "110",
    "8.5",
  ]);
});

test("an empty first header cell is kept, so the columns stay aligned", () => {
  assert.deepEqual(cells("| | Rails | rails-fast-cache | with near cache |"), [
    "",
    "Rails",
    "rails-fast-cache",
    "with near cache",
  ]);
});
