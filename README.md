# rails-fast-cache

[![Ruby CI](https://github.com/filippoliverani/rails-fast-cache/actions/workflows/ci.yml/badge.svg)](https://github.com/filippoliverani/rails-fast-cache/actions/workflows/ci.yml)
[![Gem Version](https://badge.fury.io/rb/rails-fast-cache.svg)](https://rubygems.org/gems/rails-fast-cache)

Your Rails cache store, with writes that don't make the request wait and reads that can skip the network. One line in `config/application.rb`, and `Rails.cache` stays the `ActiveSupport::Cache` store you already use.

On Redis with a 0.8 ms round trip, `Rails.cache.write` of a 20 KB fragment returns in 14 µs instead of 924 µs. With the near cache on, a read takes 4.5 µs instead of 849 µs. The [benchmark](#benchmark) section has the setup and the full table.

## Quick start

```ruby
# Gemfile
gem 'rails-fast-cache'
```

```ruby
# config/application.rb
config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'])
```

That's the whole setup. Every option `config.cache_store` accepts works here, passed as keywords.

## What changes

- **Writes run in the background.** `write` and `fetch` hand the value to a background lane and return. Writes to one key keep the order you made them in, and a busy lane stores everything that queued up in one round trip.
- **MessagePack instead of Marshal** as the default serializer.
- **Brotli instead of Zlib** as the default compressor.
- **An optional near cache** keeps recent values in the process's own memory, so repeated reads skip the backend entirely.

## When not to use it

- Another process must see a value the moment `write` returns. Background writes leave a short gap, described in [Consistency](#consistency).
- You cache custom classes and can't register MessagePack serializers for them. Pass `serializer: :marshal_7_1` to keep Marshal, or skip the gem.
- You need every intermediate value of a key to reach the backend. A key written several times while its lane is busy is stored once, with the last value.

## Requirements

- Ruby 3.2+
- Rails 7.1+
- MessagePack serializers for any custom class you cache

## Configuration

`RailsFastCache.store` takes the arguments `config.cache_store` takes, with options as keywords:

```ruby
config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], expires_in: 1.day)
```

Pass `:compressor` or `:serializer` to replace a default. When you pass `:coder`, neither default applies. `:memory_store` gets no compressor by default.

## Consistency

`write` and `fetch` return before the value is stored. A read of the same key right after can return the previous value or a miss.

Inside a Rails request on Redis, Memcache and memory stores, Rails' local cache middleware closes that gap: a read after a write in the same request returns the new value. The gap stays for other threads, other processes, jobs and scripts that run outside the middleware, and for `:file_store`.

Operations on one key run in the order they were called. `delete`, `increment`, `decrement`, `delete_multi`, `clear`, `cleanup`, `delete_matched` and `write(..., unless_exist: true)` wait for that key's queued writes (for `clear`, `cleanup` and `delete_matched`, all queued writes) and return what Rails returns.

`write` serializes the value when you call it, so changing the object afterwards does not change what is cached. Compression runs in the background with the write.

`:memory_store` writes are synchronous.

A `write_multi` with more keys than the lanes hold (`RAILS_FAST_CACHE_THREADS` x `RAILS_FAST_CACHE_MAX_QUEUE`, 300 by default) is synchronous too: it waits for its keys' queued writes, then writes the batch in one call, which is faster than queueing one write per key.

Writes that queue up while a lane is busy go to the backend together once the lane is free: in one pipelined round trip on Redis, in one call per write on the other stores. A key written more than once in that window is stored once, with its last value.

A failed background write goes to the cache logger and does not raise.

## Near cache

Without it, a read costs one round trip to the backend whatever the serializer and compressor, so reads are as fast as stock Rails. The near cache keeps values in the process's memory and answers from there:

```ruby
config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], near_cache: { expires_in: 5 })
```

`expires_in` is required: it is how many seconds this process may keep answering with a value after another process changed or deleted it. Pick the staleness you can live with. Keys that change when their content changes, like Rails fragment and Active Record cache keys, are never stale.

Within one process the near cache closes the gap described above: `read`, `read_multi`, `fetch`, `fetch_multi` and `exist?` see the process's own `write`, `write_multi`, `delete`, `delete_multi`, `increment`, `decrement`, `clear` and `delete_matched` at once.

The other keys of `near_cache:` go to `ActiveSupport::Cache::MemoryStore`, so `size:` caps the memory of each process (32 MB by default).

`read_multi` and `fetch_multi` answer the keys the process holds from memory and ask the backend for the rest in one call. A value they get from the backend stays in memory for `expires_in` seconds, or for the store's own `expires_in` when that is shorter, even when the entry was due to expire on the backend sooner.

## Benchmark

`benchmarks/rails_fast_cache.rb` compares stock `RedisCacheStore` with this gem, alternating the sides for 7 runs. Medians in microseconds per call on Ruby 4.0 with YJIT and Rails 8.1, for a 20 KB HTML fragment. `benchmarks/delay_proxy.rb` adds the network round trip.

| | Rails | rails-fast-cache | with near cache |
|---|---|---|---|
| read, Redis on loopback | 38.4 | 38.2 | 0.95 |
| read, 0.8 ms round trip | 849 | 839 | 4.5 |
| `read_multi` of 10 keys, loopback | 124 | 110 | 8.5 |
| `read_multi` of 10 keys, 0.8 ms round trip | 1201 | 1160 | 39.9 |
| write as the caller sees it, loopback | 56.4 | 3.4 | 5.0 |
| write as the caller sees it, 0.8 ms round trip | 924 | 14.2 | 21.0 |
| write until stored, loopback | 57.2 | 13.8 | 15.3 |
| write until stored, 0.8 ms round trip | 924 | 53.5 | 47.3 |

The gain on writes is what the caller stops waiting for. A tight loop of writes fills the lanes, and each lane then stores what queued up in one round trip.

## Settings

All three are read when the store is built. An invalid value raises `ArgumentError`.

| Variable | Default | Meaning |
|---|---|---|
| `RAILS_FAST_CACHE_THREADS` | 3 | Number of lanes, one thread each. A key always lands on the same lane. |
| `RAILS_FAST_CACHE_MAX_QUEUE` | 100 | Pending writes per lane, and the most a lane stores in one round trip. A full lane blocks the writer until it has room. |
| `RAILS_FAST_CACHE_EXIT_TIMEOUT` | 10 | Seconds each store waits for its queued writes when the process exits. |

## Flushing and exit

Each store flushes its queued writes when the process exits, for up to `RAILS_FAST_CACHE_EXIT_TIMEOUT` seconds. The store drops the writes still pending after that and logs an error. `exit!` and `SIGKILL` skip the flush.

`flush(timeout = nil)` waits for queued writes and returns `true` when they finished in time. `shutdown` flushes and stops the threads, and writes after it are synchronous.

## Instrumentation

`cache_write.active_support` and `cache_write_multi.active_support` fire on the calling thread. Their duration does not include the backend write, except for a synchronous `write_multi`.

## Upgrading from 2.x

- `RailsFastCache::Store.new(:x, opts)` becomes `RailsFastCache.store(:x, **opts)`.
- `Rails.cache` is now the underlying store class, not `RailsFastCache::Store`.
- `RAILS_MAX_THREADS` no longer sizes the pool. Apps that relied on it get 3 lanes until they set `RAILS_FAST_CACHE_THREADS`.
- `RAILS_FAST_CACHE_MAX_QUEUE` now counts per lane.
- `write_multi` returns the hash it was given.
- `cache_write` events fire on the calling thread and exclude backend time.
- Queued writes are flushed at exit.
- `concurrent-ruby` is no longer a direct dependency.
- Ruby 3.2+ is required.
