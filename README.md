# rails-fast-cache

[![Ruby CI](https://github.com/filippoliverani/rails-fast-cache/actions/workflows/ci.yml/badge.svg)](https://github.com/filippoliverani/rails-fast-cache/actions/workflows/ci.yml)
[![Gem Version](https://badge.fury.io/rb/rails-fast-cache.svg)](https://rubygems.org/gems/rails-fast-cache)

[rails-fast-cache.filippoliverani.com](https://rails-fast-cache.filippoliverani.com)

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

That's the whole setup. Every option `config.cache_store` accepts works here, passed as keywords. If the app already has a cache in production, read [Adding it to a running app](#adding-it-to-a-running-app) before you deploy.

## What changes

- **Writes run in the background.** `write` and `fetch` hand the value to a background lane and return. Writes to one key keep the order you made them in, and a busy lane stores everything that queued up in one round trip. `:null_store` and `:memory_store` write on the calling thread, and so does any store built with [`async_writes: false`](#configuration).
- **MessagePack instead of Marshal** as the default serializer on Redis, file and Memcache stores.
- **Brotli instead of Zlib** as the default compressor on Redis, file and Memcache stores.
- **Threads that miss the same key run the block once.** The others wait for its value. See [Coalesced misses](#coalesced-misses).

The rest is off until you ask for it:

- [Near cache](#near-cache): recent values stay in the process's own memory, so repeated reads skip the backend entirely.
- [Expiring instead of deleting](#expiring-instead-of-deleting): one reader recomputes a hot key while the others get the old value.
- [TTL jitter](#ttl-jitter): keys written together don't expire together.
- [Versioned fetch](#versioned-fetch): one frozen copy per process of a large value that rarely changes.
- [Circuit breaker](#circuit-breaker): reads stop waiting on a Redis that stopped answering.

## When not to use it

- Another process must see every value the moment `write` returns. Background writes leave a short gap, described in [Consistency](#consistency). `async_writes: false` removes it, and the caller waits for the backend again. When only some writes need it, pass `sync: true` to those.
- You cache custom classes and can't give them [MessagePack serializers](#custom-classes). Pass `serializer: :marshal_7_1` to keep Marshal, or skip the gem.
- You need every intermediate value of a key to reach the backend. A key written several times while its lane is busy is stored once, with the last value.

## Requirements

- Ruby 3.2+
- Rails 7.1+
- Rails 8.1+ for `RailsFastCache::ExpireJob`
- MessagePack serializers for any custom class you cache
- The client gem your store needs, as in plain Rails: `redis` for `:redis_cache_store`, `dalli` for `:mem_cache_store`

## Adding it to a running app

The gem reads the entries stock Rails wrote. Stock Rails can't read all of the gem's: on an entry compressed with Brotli, which means most values over 1 KB, `read` and `fetch` raise `Zlib::DataError`. During a rolling deploy the old processes would hit those entries, and so would the whole app if you removed the gem later.

Give the new store its own `namespace:`, so the two never share a key:

```ruby
config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], namespace: 'fast')
```

The cache starts cold, and until the deploy ends a `delete` in an old process does not reach the new entries.

## Configuration

`RailsFastCache.store` takes the arguments `config.cache_store` takes, with options as keywords:

```ruby
config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], expires_in: 1.day)
```

These options are the gem's own:

| Option | Default | What it does |
|---|---|---|
| `async_writes:` | `true` | `false` keeps writes on the calling thread, as described below |
| `coalesce:` | `true` | `false` lets every thread that misses a key run the block: [Coalesced misses](#coalesced-misses) |
| `near_cache:` | off | `{ expires_in: 5 }` answers repeated reads from memory: [Near cache](#near-cache) |
| `expires_in_jitter:` | `0` | a ratio, at least 0 and below 1, that spreads out expiries: [TTL jitter](#ttl-jitter) |
| `circuit_breaker:` | off | `{}` stops calling a Redis that doesn't answer: [Circuit breaker](#circuit-breaker) |

Pass `:compressor` or `:serializer` to replace a default. When you pass `:coder`, neither default applies. `:memory_store` and `:null_store` keep Rails' own defaults, so a memory store copies strings directly and passes hashes, arrays and other objects through Marshal.

To keep writes on the calling thread, pass `async_writes: false`:

```ruby
config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], async_writes: false)
```

`write`, `write_multi` and `delete` then run on the calling thread and return what Rails returns, no lane thread starts, and `flush` returns `true`. `expire`, `expire_matched`, `bump_version` and `fetch_versioned` still work. The option turns off background writes only: `near_cache`, `coalesce`, `circuit_breaker` and `expires_in_jitter` each have their own setting, and the MessagePack and Brotli defaults still apply.

### Custom classes

`write` and `fetch` raise `ActiveSupport::MessagePack::UnserializableObjectError` for an object MessagePack can't serialize. Give the class these two methods:

```ruby
class Money
  attr_reader :cents

  def initialize(cents) = @cents = cents

  def to_msgpack_ext = cents.to_s
  def self.from_msgpack_ext(string) = new(Integer(string))
end
```

`serializer: :marshal_7_1` keeps Marshal for the whole store instead.

### Settings

These environment variables are read when the store is built. An invalid value raises `ArgumentError`.

| Variable | Default | Meaning |
|---|---|---|
| `RAILS_FAST_CACHE_THREADS` | 3 | Number of lanes, one thread each. A key always lands on the same lane. |
| `RAILS_FAST_CACHE_MAX_QUEUE` | 100 | Pending writes per lane, and the most a lane stores in one round trip. A full lane blocks the writer until it has room. |
| `RAILS_FAST_CACHE_EXIT_TIMEOUT` | 10 | Seconds each store waits for its queued writes when the process exits. |

## Consistency

Unless the store has `async_writes: false`, `write` and `fetch` return before the value is stored. A read of the same key right after can return the previous value or a miss.

Inside a Rails request on Redis and Memcache, Rails' local cache middleware closes that gap: a read after a write in the same request returns the new value. The gap stays for other threads, other processes, jobs and scripts that run outside the middleware, and for `:file_store`.

Operations on one key run in the order they were called. `delete`, `increment`, `decrement`, `delete_multi`, `clear`, `cleanup`, `delete_matched`, `write(..., unless_exist: true)` and `write(..., sync: true)` wait for that key's queued writes (for `clear`, `cleanup` and `delete_matched`, all queued writes) and return what Rails returns.

When another process must see a value as soon as the call returns, pass `sync: true`:

```ruby
Rails.cache.write('k', value, sync: true) # => true when stored, false when not
```

It runs on the calling thread after the key's queued writes and returns `true` or `false`, never `nil`. It goes through the near cache and the circuit breaker: a failed write is not kept near, and a write skipped on an open circuit returns `false`. `fetch('k', sync: true) { ... }` stores a miss the same way before returning. `write_multi` and `fetch_multi` do not apply `sync:`.

`write` serializes the value when you call it, so changing the object afterwards does not change what is cached. Compression runs in the background with the write.

`:memory_store` writes are synchronous.

A `write_multi` with more keys than the lanes hold (`RAILS_FAST_CACHE_THREADS` x `RAILS_FAST_CACHE_MAX_QUEUE`, 300 by default) is synchronous too: it waits for its keys' queued writes, then writes the batch in one call, which is faster than queueing one write per key.

Writes that queue up while a lane is busy go to the backend together once the lane is free: in one pipelined round trip on Redis, in one call per write on the other stores. A key written more than once in that window is stored once, with its last value.

A failed background write does not raise. On Redis it goes to the store's `error_handler`, which by default writes to the cache logger. On the other stores it goes to the cache logger.

A delete skipped while the [circuit breaker](#circuit-breaker) is open leaves the entry in Redis, and readers get it again once Redis is back, as they do after a delete that times out.

## Flushing and exit

Each store flushes its queued writes when the process exits, for up to `RAILS_FAST_CACHE_EXIT_TIMEOUT` seconds. The store drops the writes still pending after that and logs an error. `exit!` and `SIGKILL` skip the flush.

A forked process starts its own lanes, so the store works in a preloading server. Writes queued in the parent stay with the parent.

`flush(timeout = nil)` waits for queued writes and returns `true` when they finished in time. `shutdown` flushes and stops the threads, and writes after it are synchronous.

## Near cache

Without it, a read costs one round trip to the backend whatever the serializer and compressor, so reads are as fast as stock Rails. The near cache keeps values in the process's memory and answers from there:

```ruby
config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], near_cache: { expires_in: 5 })
```

`expires_in` is required: it is how many seconds this process may keep answering with a value after another process changed or deleted it. Pick the staleness you can live with. Keys that change when their content changes, like Rails fragment and Active Record cache keys, are never stale.

Within one process the near cache closes the gap described above: `read`, `read_multi`, `fetch`, `fetch_multi` and `exist?` see the process's own `write`, `write_multi`, `delete`, `delete_multi`, `increment`, `decrement`, `clear` and `delete_matched` at once.

The other keys of `near_cache:` go to `ActiveSupport::Cache::MemoryStore`, so `size:` caps the memory of each process (32 MB by default).

`read_multi` and `fetch_multi` answer the keys the process holds from memory and ask the backend for the rest in one call. A value they get from the backend stays in memory for `expires_in` seconds, or for the store's own `expires_in` when that is shorter, even when the entry was due to expire on the backend sooner.

A background write that fails on the backend stays in the near cache of the process that made it until `expires_in` passes. Pass `sync: true` to a write that must not.

## Expiring instead of deleting

Deleting a hot key sends every reader to recompute it at once. Expiring it keeps the old value in the backend for `race_condition_ttl` seconds: the first `fetch` with `race_condition_ttl` recomputes, and the other readers get the old value until it is done.

```ruby
Rails.cache.expire('products/42', race_condition_ttl: 10)                 # => true when an entry was expired
Rails.cache.expire_multi(%w[products/1 products/2], race_condition_ttl: 10) # => 2
Rails.cache.expire_matched('views/products*', race_condition_ttl: 10)      # => number of entries expired
Rails.cache.expire_matched('views/*', race_condition_ttl: 10) { |key| key.end_with?('/en') }
cursor, count = Rails.cache.expire_matched_page('views/*', { race_condition_ttl: 10 }, cursor: nil)
```

- `race_condition_ttl` comes from the call or from the store's options. The entry stays in the backend for twice that long, as Rails does when it serves a stale entry.
- Without a `race_condition_ttl` of at least one second the entry is deleted, since readers that pass no `race_condition_ttl` would delete it on their first read anyway. Rails rounds it down to whole seconds, and so does `expire`.
- An entry that is already expired is left alone, so expiring it twice does not keep the old value longer.
- An entry the store cannot decode, like a raw counter or a `raw: true` value, is left alone and not counted, with or without `race_condition_ttl`. `delete` and `delete_matched` remove it. On `:memory_store` and `:file_store` a counter is an ordinary entry, and is expired or deleted like one.
- The matcher is a glob string. The store's namespace is added to it, and the block gets each key without the namespace.
- `expire_matched_page` returns the cursor of the next page and the count. Pass `cursor: nil` to start. A `nil` cursor back means the walk is done. The cursor is opaque.
- On Redis, errors from the Lua script and from `SCAN` raise, as `delete_matched` does. Deleting, and reading and rewriting each entry, go through Rails' failsafe as `delete` does. The store's error handler gets the error, and the entries of that call count as not expired. On `Redis::Distributed` each node's batch has its own failsafe, so a node that is down does not stop deletes on the others.
- Expiring waits for the key's queued writes, and `expire_matched` waits for all of them.
- The calling process drops its near cache copy and its request-local copy. Other processes keep their near cache copy until the near cache `expires_in` passes.

| Backend | By key | By glob |
|---|---|---|
| Redis | inside Redis, one Lua script call per 100 keys | yes, with `SCAN` |
| Redis with a custom `coder:` | marks by reading and rewriting each entry, deletes with one `MGET` and one `UNLINK` per 100 keys | yes, with `SCAN` |
| `Redis::Distributed` | marks by reading and rewriting each entry, deletes with one `MGET` and one `UNLINK` per node per 100 keys | raises `NotImplementedError` |
| `:memory_store` | yes | yes, one page |
| `:null_store` | no-op | no-op |
| `:mem_cache_store` | marks by reading and rewriting each entry, deletes with one `get_multi` per 100 keys, then one delete per entry | raises `NotImplementedError` |
| `:file_store` | yes | raises `NotImplementedError` |

On Redis a Lua script changes the 8 bytes that hold the entry's expiry, and the value never moves between your app and Redis. The script reads each batch of 100 keys with one `MGET`, and what it does next depends on the server:

| Server | Writes the new expiry with | Caps the TTL with | Commands per 1,000 live entries |
|---|---|---|---|
| Redis 8.4 or later | one `MSETEX` per batch | one `PEXPIRE` per entry | 1,030 |
| Redis 7.0 to 8.3, or a server that rejects `MSETEX`, such as Valkey | one `SETRANGE` per entry | one `PEXPIRE` per entry | 2,020 |
| Redis before 7.0 | one `SETRANGE` per entry | one `PTTL` per entry, and a `PEXPIRE` when the TTL is too long | up to 3,020 |

An entry that is already expired costs no command of its own. With `race_condition_ttl`, a key that holds another Redis type, like a list, is skipped and not counted.

Fewer commands cost more work per value, so check this if you cache large ones:

- **Server time grows with value size.** The script reads every value, and on Redis 8.4 or later writes it back. Marking 1,000 entries of 10 KB takes 38.4 ms, against 9.1 ms for entries under 100 bytes (see [Benchmark](#benchmark)).
- **Replicas and the append-only file get the whole value on Redis 8.4 or later.** A 10 KB value adds about 10 KB to the file with `MSETEX`. `SETRANGE` adds about 120 bytes whatever the size.

The store checks at build time that its coder lays entries out the way the script expects. A custom `coder:`, or a Rails version that changes the layout, falls back to reading and rewriting each entry. The script needs Lua scripting, which some managed Redis offerings turn off. There, `expire` with `race_condition_ttl` raises `Redis::CommandError`. Without it, `expire` deletes nothing and returns `false`, and the store's `error_handler` gets the error.

To mark an entry expired on the other stores, and on that fallback, `expire` reads the entry and writes it back. A value another process writes between the two is replaced by the old one, already expired, which costs one extra recompute.

### Expiring in the background

`RailsFastCache::ExpireJob` walks one or more globs page by page with Active Job continuations, so a deploy that interrupts it resumes on the page it had not finished:

```ruby
RailsFastCache::ExpireJob.perform_later('views/products*', 'views/categories*', race_condition_ttl: 10)
```

It needs Rails 8.1 and reads `Rails.cache`. To run something after the walk, subclass it and add a step:

```ruby
class ExpireViewsJob < RailsFastCache::ExpireJob
  def perform(*matchers, **options)
    super
    step :purge_cdn
  end

  private

  def purge_cdn = Cdn.purge_all
end
```

Override the private `cache_store` method to walk another store.

After each page, the last one included, the job calls the private `after_page(step, scanned)`, which does nothing by default. `scanned` is the number of keys the page returned for the glob, whether or not they were expired, and can be 0. Override it to pace the walk or to checkpoint:

```ruby
class PacedExpireJob < RailsFastCache::ExpireJob
  private

  def after_page(step, scanned)
    sleep 0.05 if scanned.positive?
    step.checkpoint!
  end
end
```

The job counts `scanned` with a block it passes to `expire_matched_page`, so a `cache_store` that forwards `expire_matched_page` must pass on the block it is given.

The job names its steps `expire_0`, `expire_1` and so on, one per glob. If it replaces a job of yours that used other step names, a walk the old job serialized raises `ActiveJob::Continuation::InvalidStepError` when it resumes. Override the private `step_prefix` with the old name, and the walk resumes at its cursor:

```ruby
class ReexpireJob < RailsFastCache::ExpireJob
  private def step_prefix = 'reexpire'
end
```

The serialized cursor must be one `expire_matched_page` accepts, which on Redis is a `SCAN` cursor.

## TTL jitter

Keys written together with the same `expires_in` expire together and are recomputed together. `expires_in_jitter:` spreads them out:

```ruby
config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], expires_in_jitter: 0.05)
```

Each `write` draws its expiry within 5% either side of `expires_in`. A `write_multi` draws once for all its keys. An explicit `expires_at:` on `write` is kept as given. The default is 0, no jitter.

With background writes the backend keeps every entry until the longest possible expiry, `expires_in * (1 + ratio)`, so that writes queued together can still be stored in one round trip. The entry itself expires at its draw, so a read after that is a miss, but the backend can hold it for up to `2 * ratio * expires_in` longer.

## `fetch_multi` and `race_condition_ttl`

Rails' `fetch_multi` ignores `race_condition_ttl`: every caller that finds an entry expired recomputes it. With a `race_condition_ttl` of at least one second, this gem's `fetch_multi` reads all the keys in one call, then runs `fetch` for each one it missed, so other readers get the old value while it recomputes. On `:memory_store` and `:file_store` it skips the batched read and runs `fetch` for every key, since Rails' batched read on those stores deletes the expired entries `fetch` would serve.

That costs one backend read per missed key, and instrumentation emits one `cache_read_multi` event plus one `fetch` group per miss. Without `race_condition_ttl`, `fetch_multi` reads the keys in one call and [coalesces](#coalesced-misses) each miss. With `force: true` it is Rails' own, and so it is with `coalesce: false` when there is no `race_condition_ttl`.

## Versioned fetch

The near cache still copies a value on every read. A string is cheap to copy, but a hash or an array goes through Marshal, and a large one can take as long to read as it does from Redis on loopback. For large values that rarely change, like translations or configuration, `fetch_versioned` keeps one frozen copy per process:

```ruby
translations = Rails.cache.fetch_versioned('i18n/translations', revalidate_after: 5) { load_translations }
Rails.cache.bump_version('i18n/translations')
```

- Between revalidations a call touches no backend and copies nothing.
- Every `revalidate_after` seconds (default 5) it reads a small version key, and reads the value again only when the version changed. The interval counts from the read of the version key, so a slow block does not postpone the next check.
- The process keeps a deep-frozen copy: changing it raises `FrozenError`. The object the block returns stays as it was.
- `bump_version` makes every process load a new value at its next revalidation. It writes a new version key on the calling thread and returns `true` when the new version reached the backend, `false` when it did not.
- The other options go to `fetch` for the value key. `namespace:` applies to the version key and the copy too, so pass the same one to `bump_version`.
- On a store that keeps nothing, like `:null_store`, each process loads the value once and loads it again after its own `bump_version`. A `bump_version` in another process is not seen.
- With the near cache on, the version key is answered from memory too, so a bump can take `revalidate_after` plus the near cache `expires_in` to reach other processes.

## Coalesced misses

When threads of one process miss the same key at the same time, only the first one runs the block. The others wait and return its value, and the key is written once. This holds for `fetch` and `fetch_multi`, and it is on by default. To turn it off:

```ruby
config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], coalesce: false)
```

- It works per process. Two processes that miss the same key each run the block.
- The waiting threads get a copy made through the store's coder, the value a cache hit would return. The thread that ran the block gets the block's own object, as it does without the gem.
- When the block raises, every waiting thread raises the same error. When the thread running it ends another way (killed, or by `Rack::Timeout`), one of the waiting threads runs the block again.
- `force: true` is never coalesced, and a `fetch` with another `version:` runs its own block.
- After `delete`, `delete_multi`, `expire`, `expire_multi` or `expire_matched`, the next `fetch` of the key runs its block even while an older one is still running. `write`, `clear` and `delete_matched` don't have that effect.
- `skip_nil: true` keeps a nil result out of the cache.
- A thread that misses the key after the block finished, but before its value can be read, runs the block again. With background writes that window lasts as long as the lane takes to store the value.
- A block with side effects runs once per group of waiting threads, not once per thread.
- Two blocks on two threads that each fetch the other's key wait for each other forever. On one thread, the same pair already recurses without end.

A coalesced `fetch_multi` reads the keys in one call, then writes each miss with its own `write`. Instrumentation emits `cache_read_multi` without `super_operation: :fetch_multi`, then one `cache_write` per miss instead of one `cache_write_multi`.

## Circuit breaker

When Redis accepts connections and stops answering, every read waits out the timeouts: about 2 seconds with Rails' defaults. The circuit breaker stops calling Redis after a run of failures:

```ruby
config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], circuit_breaker: { error_threshold: 5, error_timeout: 5 })
```

- After `error_threshold` operations in a row fail to reach Redis (a timeout, a refused or lost connection), the circuit opens. A success sets the count back to zero. Other errors don't count either way.
- While it is open, operations skip Redis and the `error_handler` and return what Rails returns on an error: `nil` for a read, `{}` for `read_multi`, `false` for a delete. `fetch` runs its block.
- `error_timeout` seconds after the last failure, one operation goes to Redis and the others stay skipped. If it succeeds, the circuit closes. If it fails, the circuit stays open for another `error_timeout`.
- Queued writes count too. While the circuit is open they are dropped without a log line.
- `expire_matched` and `delete_matched` try Redis on an open circuit too, and raise when it doesn't answer. So do `expire` and `expire_multi` with a `race_condition_ttl`. Without one, or on a store with a custom `coder:`, they are skipped and return `false` and `0`.
- Both keys default to 5, so `circuit_breaker: {}` is enough. Without the option there is no breaker.
- It works with a single-node `:redis_cache_store` only. On another store, or on `Redis::Distributed`, the option raises `ArgumentError`. The gem consumes the option, so redis-client's own `circuit_breaker` never sees it.

## Instrumentation

`cache_write.active_support` and `cache_write_multi.active_support` fire on the calling thread. Their duration does not include the backend write, except for a synchronous `write_multi`, a `write` with `sync: true` or `unless_exist: true`, and every write on a store that writes on the calling thread.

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

To run it yourself, against Redis on `localhost:6379`:

```sh
bundle exec ruby benchmarks/rails_fast_cache.rb

ruby benchmarks/delay_proxy.rb 16379 0.0005 &
REDIS_URL=redis://127.0.0.1:16379/0 ROUNDS=10 bundle exec ruby benchmarks/rails_fast_cache.rb
```

The proxy listens on port 16379 and holds each reply for 0.5 ms, which made the 0.8 ms round trip in the table once the proxy's own overhead was added. The scripts write under their own namespaces and delete what they wrote.

The gain on writes is what the caller stops waiting for. A tight loop of writes fills the lanes, and each lane then stores what queued up in one round trip.

`benchmarks/expire.rb` expires 1000 keys holding the same fragment on Redis on loopback, median of 7 runs: 9.1 ms with the script on Redis 8.12, 93.6 ms reading and rewriting each entry (the fallback), and 1.2 ms for `delete_multi` of the same keys. The fragment compresses to under 100 bytes. With values that take 10 KB each once stored, the script takes 38.4 ms. Without `race_condition_ttl` it deletes them in 2.9 ms with the script, 11.5 ms on Redis with a custom `coder:`, and 42.1 ms on Memcache.

`benchmarks/resilience.rb` runs against Redis on loopback, with a 50 ms block. 20 threads that `fetch` one cold key ran the block 20 times in 64 ms without coalescing, and once in 71 ms with it. 20 threads running `fetch_multi` on three cold keys ran it 60 times without coalescing and 3 times with it, both in 168 ms. Coalescing saves the work the block does, not the caller's wait: every thread still waits for one run of the block.

Against a server that accepts connections and never answers, every read took 2008 to 2024 ms without a breaker. With `circuit_breaker: { error_threshold: 3 }`, the first three reads took 2006 to 2011 ms, the next five took under 1 ms, and a read on the open circuit took a median of 4 µs over 2000 reads.

## Upgrading from 4.0

- `expire`, `expire_multi` and `expire_matched` with `race_condition_ttl` take Redis longer on large values, and on Redis 8.4 or later they send each whole value to the replicas and the append-only file. [Expiring instead of deleting](#expiring-instead-of-deleting) has the figures.
- With `race_condition_ttl` they skip a key that holds another Redis type, like a list, instead of raising `Redis::WrongTypeError`.

## Upgrading from 3.x

- `:memory_store` and `:null_store` keep Rails' own coder instead of MessagePack. Pass `serializer: :message_pack` to keep the 3.x behavior.
- A wrapped `:null_store` writes on the calling thread and starts no lane thread.
- `bump_version` writes a new version key instead of deleting it, and returns `true` when the new version reached the backend and `false` when it did not. It returned `nil`.
- On a store that keeps nothing, like `:null_store`, `fetch_versioned` runs its block once per process instead of once per `revalidate_after`, and again after the process's own `bump_version`.
- `expire`, `expire_multi` and `expire_matched` leave an entry the store cannot decode, like a raw counter or a `raw: true` value, and do not count it. `delete` and `delete_matched` still remove it.

## Upgrading from 2.x

- `RailsFastCache::Store.new(:x, opts)` becomes `RailsFastCache.store(:x, **opts)`.
- `Rails.cache` is now the underlying store class, not `RailsFastCache::Store`.
- `RAILS_MAX_THREADS` no longer sizes the pool. Apps that relied on it get 3 lanes until they set `RAILS_FAST_CACHE_THREADS`.
- `RAILS_FAST_CACHE_MAX_QUEUE` now counts per lane.
- `write_multi` returns the hash it was given.
- `cache_write` events fire on the calling thread and exclude backend time.
- Queued writes are flushed at exit.
- Threads that miss the same key at the same time run the block once. Pass `coalesce: false` to keep one run per thread.
- `concurrent-ruby` is no longer a direct dependency.
- Ruby 3.2+ is required.

## Development

```sh
bundle install
bundle exec rake
```

`rake` runs RuboCop, the specs and `bundle:audit`. The specs need Redis 8.4 or later on `localhost:6379` and memcached on `localhost:11211`. They write to Redis database 0 and delete keys there, so point `REDIS_URL` at another server if yours holds data you want to keep.

The site in `site/` quotes this README, and its build fails when a quoted line is missing here:

```sh
node --test site/*.test.mjs
cd site && npm ci && npm run build
```

## License

[MIT](LICENSE.txt)
