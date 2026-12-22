# Changelog

All notable changes to this project are documented in this file. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [4.1.0] - 2026-12-22

### Added

- `RailsFastCache.store(..., async_writes: false)` runs `write`, `write_multi` and `delete` on the calling thread, returns what Rails returns and starts no lane thread. `near_cache`, `coalesce`, `circuit_breaker`, `expires_in_jitter` and the MessagePack and Brotli defaults are not affected.
- `RailsFastCache::ExpireJob` names its steps with the private `step_prefix`, `'expire'` by default. A subclass overrides it to resume a walk serialized by a job with other step names.

### Changed

- `expire`, `expire_multi` and `expire_matched` with `race_condition_ttl` send Redis 8.4 or later about 1,030 commands per 1,000 live entries, down from 4,010. Redis 7.0 to 8.3, and servers that reject `MSETEX`, get about 2,020. Redis before 7.0 gets up to 3,020. An entry that is already expired costs no command of its own.
- Behavior change: marking large values expired takes Redis longer, because the script now reads the whole value and, on Redis 8.4 or later, writes it back. Per 1,000 keys on Redis 8.12, `benchmarks/expire.rb` went from 5.2 to 38.4 ms with 10 KB values, and from 5.9 to 9.1 ms with values under 100 bytes.
- Behavior change: on Redis 8.4 or later, marking an entry expired sends its whole value to the replicas and the append-only file, because `MSETEX` replaces the value. A 10 KB value adds about 10 KB to the file. Other servers still patch 8 bytes with `SETRANGE`, which adds about 120 bytes whatever the value size.
- Behavior change: `expire`, `expire_multi` and `expire_matched` with `race_condition_ttl` skip a key that holds another Redis type, like a list, and do not count it. They raised `Redis::WrongTypeError`.

### Fixed

- On Redis, `write_multi` on a store with `near_cache:` no longer keeps its values in this process when Redis did not store them. It kept them when the batch was larger than the lane queues, so this process read values no other process could see.

## [4.0.0] - 2026-12-21

### Added

- `RailsFastCache::ExpireJob` calls the private `after_page(step, scanned)` after each page, with the number of keys the page scanned. It does nothing by default, and a subclass overrides it to pace the walk or to checkpoint.
- `write(name, value, sync: true)` stores the value on the calling thread, after the key's queued writes, and returns `true` or `false`. `fetch(name, sync: true) { ... }` stores a miss the same way. `write_multi` and `fetch_multi` do not apply `sync:`.

### Changed

- Behavior change: `:memory_store` and `:null_store` no longer get MessagePack, and keep Rails' own coder. Pass `serializer: :message_pack` to keep it.
- Behavior change: a wrapped `:null_store` writes on the calling thread and starts no lane thread.
- `bump_version` writes a new version key on the calling thread instead of deleting it, and returns `true` when the new version reached the backend and `false` when it did not. It returned `nil`.
- Behavior change: on a store that keeps nothing, like `:null_store`, `fetch_versioned` runs its block once per process instead of once per `revalidate_after`, and again after the process's own `bump_version`. A `bump_version` in another process is not seen there.
- Behavior change: `expire`, `expire_multi` and `expire_matched` leave an entry the store cannot decode, like a raw counter or a `raw: true` value, and do not count it. This holds when they mark entries expired (`race_condition_ttl` of one second or more) and when they delete them (no `race_condition_ttl`, or under one second). `delete` and `delete_matched` still remove it.
- Deleting without `race_condition_ttl` reads the keys in batches instead of one at a time: one `MGET` and one `UNLINK` per 100 keys on Redis with a custom `coder:`, one of each per node per 100 keys on `Redis::Distributed`, and one `get_multi` per 100 keys on Memcache. On `Redis::Distributed` a node that is down does not stop deletes on the others.

### Fixed

- `expire_matched` and `expire_matched_page` on a single-node Redis store with a custom `coder:` walk keys with `SCAN` instead of raising `NotImplementedError`.
- `expire_matched` and `expire_matched_page` on `:null_store` return `0` and `[nil, 0]` instead of raising `NotImplementedError`.
- `fetch_versioned` counts `revalidate_after` from the read of the version key, not from the end of the block, so a slow block no longer postpones the next check.

## [3.1.0] - 2026-12-18

### Added

- `expire`, `expire_multi`, `expire_matched` and `expire_matched_page` mark entries as expired and keep them for `race_condition_ttl`, so one reader recomputes while the others get the old value. On Redis a Lua script rewrites the entry's expiry in place without moving the value over the network.
- `RailsFastCache::ExpireJob` expires one or more globs page by page in the background, and resumes after an interruption on the page it had not finished. It needs Rails 8.1+.
- `expires_in_jitter:` on `RailsFastCache.store` spreads the expiry of each write within a ratio of `expires_in`, so keys written together are not recomputed together. An explicit `expires_at:` is never jittered.
- `fetch_multi` honors `race_condition_ttl`: other readers get the old value while it recomputes expired entries.
- `fetch_versioned` and `bump_version` keep one frozen copy per process of a large value that rarely changes, and reload it only when its version changes.
- `circuit_breaker: { error_threshold:, error_timeout: }` on a single-node `:redis_cache_store` stops calling Redis after `error_threshold` failures in a row. Every `error_timeout` seconds it lets one operation through to check whether Redis is back.

### Changed

- `fetch` and `fetch_multi` coalesce misses by default. When threads of one process miss the same key at the same time, the first one runs the block and the others wait for its value. Pass `coalesce: false` to `RailsFastCache.store` to turn it off.
- The waiting threads get a copy of the value made through the store's coder, the value a cache hit would return.
- A coalesced `fetch_multi` writes each miss with its own `write`. Instrumentation emits `cache_read_multi` without `super_operation: :fetch_multi`, then one `cache_write` per miss instead of one `cache_write_multi`.

## [3.0.0] - 2026-12-18

### Added

- `RailsFastCache.store(name, *args, **options)` builds the store. It returns the real Active Support cache store, with background writes, MessagePack and Brotli. `:memory_store` gets no Brotli, and a `coder:` option turns off both MessagePack and Brotli.
- Background writes run on lanes: a fixed set of threads, each with its own queue. A key always lands on the same lane, so writes to it are stored in the order they were made.
- A lane stores everything that queued up in one round trip.
- An optional near cache, `near_cache: { expires_in: }`, keeps recent values in the process's own memory, so repeated reads skip the backend. `read_multi` and `fetch_multi` are answered from it too.
- Queued writes are flushed at exit, for at most `RAILS_FAST_CACHE_EXIT_TIMEOUT` seconds (default 10).
- `RAILS_FAST_CACHE_THREADS` sets the number of lanes (default 3).

### Changed

- `Rails.cache` is the underlying store class, not `RailsFastCache::Store`.
- `RAILS_MAX_THREADS` no longer sizes the pool.
- `RAILS_FAST_CACHE_MAX_QUEUE` counts per lane, and a full lane blocks the writer until it has room.
- A `write_multi` larger than the lanes can hold waits for its keys and writes synchronously in one call.
- `write_multi` returns the hash it was given.
- `cache_write` events fire on the calling thread and exclude backend time.
- Ruby 3.2+ is required.
- Publishing the gem requires RubyGems MFA.

### Removed

- `RailsFastCache::Store` and `RailsFastCache::Scheduler`. Use `RailsFastCache.store` instead.
- The `concurrent-ruby` dependency.

### Fixed

- Two writes to the same key could be stored out of order.
- Queued writes were lost, or hung the process, at exit.

## [2.0.2] - 2026-07-01

### Fixed

- `read_serialized_entry` and `write_serialized_entry` dropped their arguments when they were passed on to the wrapped store.

## [2.0.1] - 2026-07-01

No code changes from 2.0.0. Tagged but never published to RubyGems.

## [2.0.0] - 2026-07-01

### Changed

- `fetch` and `fetch_multi` also write in the background on a miss, not only `write` and `write_multi`.
- Background writes run on a thread pool owned by each store instead of Active Job. `RAILS_MAX_THREADS` sizes it and `RAILS_FAST_CACHE_MAX_QUEUE` bounds its queue. When the queue is full, the caller runs the write.
- Write failures are logged through the wrapped store's logger instead of being dropped silently.
- `namespace`, `options`, `read_counter`, `write_counter`, `silence` and `silence?` are delegated to the wrapped store. `key_matcher` and `new` are not delegated anymore.

### Added

- `flush` waits for pending writes without shutting the pool down.

## [1.1.0] - 2024-09-02

### Added

- Methods `RailsFastCache::Store` doesn't define are delegated to the wrapped store.

## [1.0.0] - 2024-07-05

### Added

- `RailsFastCache::Store.supports_cache_versioning?`, so Rails uses versioned cache keys with the store.
- `RailsFastCache::Scheduler` runs background writes on an in-process thread pool sized by `RAILS_MAX_THREADS` (default 3), with a queue of 100. When the queue is full, the caller runs the write.

## [0.0.1] - 2024-02-14

### Added

- `RailsFastCache::Store` wraps an Active Support cache store and writes in the background through Active Job.
- Brotli is the default compressor instead of Zlib.
- MessagePack is the default serializer instead of Marshal.

[Unreleased]: https://github.com/filippoliverani/rails-fast-cache/compare/v4.1.0...HEAD
[4.1.0]: https://github.com/filippoliverani/rails-fast-cache/compare/v4.0.0...v4.1.0
[4.0.0]: https://github.com/filippoliverani/rails-fast-cache/compare/v3.1.0...v4.0.0
[3.1.0]: https://github.com/filippoliverani/rails-fast-cache/compare/v3.0.0...v3.1.0
[3.0.0]: https://github.com/filippoliverani/rails-fast-cache/compare/v2.0.2...v3.0.0
[2.0.2]: https://github.com/filippoliverani/rails-fast-cache/compare/v2.0.1...v2.0.2
[2.0.1]: https://github.com/filippoliverani/rails-fast-cache/compare/v2.0.0...v2.0.1
[2.0.0]: https://github.com/filippoliverani/rails-fast-cache/compare/v1.1.0...v2.0.0
[1.1.0]: https://github.com/filippoliverani/rails-fast-cache/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/filippoliverani/rails-fast-cache/compare/v0.0.1...v1.0.0
[0.0.1]: https://github.com/filippoliverani/rails-fast-cache/releases/tag/v0.0.1
