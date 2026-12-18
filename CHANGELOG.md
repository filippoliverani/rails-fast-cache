# Changelog

All notable changes to this project are documented in this file. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## 3.1.0

### Added

- `expire`, `expire_multi`, `expire_matched` and `expire_matched_page` mark entries as expired and keep them for `race_condition_ttl`, so one reader recomputes while the others get the old value. On Redis a Lua script rewrites the entry's expiry in place without moving the value over the network.
- `RailsFastCache::ExpireJob` expires one or more globs page by page in the background, and resumes after an interruption on the page it had not finished. It needs Rails 8.1+.
- `expires_in_jitter:` on `RailsFastCache.store` spreads the expiry of each write within a ratio of `expires_in`, so keys written together are not recomputed together. An explicit `expires_at:` is never jittered.
- `fetch_multi` honors `race_condition_ttl`: other readers get the old value while it recomputes expired entries.
- `fetch_versioned` and `bump_version` keep one frozen copy per process of a large value that rarely changes, and reload it only when its version changes.

## 3.0.0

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

No code changes from 2.0.0.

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

[Unreleased]: https://github.com/filippoliverani/rails-fast-cache/compare/v2.0.2...HEAD
[2.0.2]: https://github.com/filippoliverani/rails-fast-cache/compare/v2.0.1...v2.0.2
[2.0.1]: https://github.com/filippoliverani/rails-fast-cache/compare/v2.0.0...v2.0.1
[2.0.0]: https://github.com/filippoliverani/rails-fast-cache/compare/v1.1.0...v2.0.0
[1.1.0]: https://github.com/filippoliverani/rails-fast-cache/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/filippoliverani/rails-fast-cache/compare/v0.0.1...v1.0.0
[0.0.1]: https://github.com/filippoliverani/rails-fast-cache/releases/tag/v0.0.1
