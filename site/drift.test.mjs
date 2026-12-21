import { test } from "node:test";
import assert from "node:assert/strict";
import { missing } from "./drift.mjs";

test("every fact is in the README", () => {
  const facts = {
    install: { gemfile: "gem 'rails-fast-cache'" },
    requirements: ["Rails 8.1+ for `RailsFastCache::ExpireJob`"],
  };
  const readme = [
    "```ruby",
    "gem 'rails-fast-cache'",
    "```",
    "- Rails 8.1+ for `RailsFastCache::ExpireJob`",
  ].join("\n");

  assert.deepEqual(missing(readme, facts), []);
});

test("a lost line is named even when a longer line contains it", () => {
  const facts = {
    install: { config: "config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'])" },
    features: {
      nearCache: "config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], near_cache: { expires_in: 5 })",
    },
    requirements: ["Rails 7.1+"],
  };
  const readme = [
    "config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], near_cache: { expires_in: 5 })",
    "- Rails 8.1+",
  ].join("\n");

  assert.deepEqual(missing(readme, facts), [
    "config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'])",
    "Rails 7.1+",
  ]);
});

test("a fact found only inside a longer word is named", () => {
  const facts = { env: "RAILS_FAST_CACHE_THREAD" };
  const readme = "`RAILS_FAST_CACHE_THREADS` x `RAILS_FAST_CACHE_MAX_QUEUE`, 300 by default";

  assert.deepEqual(missing(readme, facts), ["RAILS_FAST_CACHE_THREAD"]);
});
