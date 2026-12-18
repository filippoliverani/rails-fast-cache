# Rails Fast Cache

`RailsFastCache.store` returns your Rails cache store with three changes:
- Brotli as the default compressor instead of Zlib
- MessagePack as the default serializer instead of Marshal
- writes run in the background, in the order they were called for each key

Since 3.0 the gem no longer wraps the store in a class of its own: `Rails.cache` is the `ActiveSupport::Cache` store you asked for.

## Requirements

- Ruby 3.2+
- Rails 7.1+
- MessagePack serializers for any custom class you cache

## Installation

`Gemfile`

```ruby
gem 'rails-fast-cache'
```

## Configuration

`RailsFastCache.store` takes the arguments `config.cache_store` takes, with options as keywords:

```ruby
class Application < Rails::Application
  ...
  config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'])
```

Pass `:compressor` or `:serializer` to replace a default. When you pass `:coder`, neither default applies. `:memory_store` gets no compressor by default.

## Consistency

`write` and `fetch` return before the value is stored. A read of the same key right after can return the previous value or a miss.

Inside a Rails request on Redis, Memcache and memory stores, Rails' local cache middleware closes that gap: a read after a write in the same request returns the new value. The gap stays for other threads, other processes, jobs and scripts that run outside the middleware, and for `:file_store`.

Operations on one key run in the order they were called. `delete`, `increment`, `decrement`, `delete_multi`, `clear`, `cleanup`, `delete_matched` and `write(..., unless_exist: true)` wait for that key's queued writes (for `clear`, `cleanup` and `delete_matched`, all queued writes) and return what Rails returns.

`write` serializes the value when you call it, so changing the object afterwards does not change what is cached.

`:memory_store` writes are synchronous.

A `write_multi` with more keys than the lanes hold (`RAILS_FAST_CACHE_THREADS` x `RAILS_FAST_CACHE_MAX_QUEUE`, 300 by default) is synchronous too: it waits for its keys' queued writes, then writes the batch in one call, which is faster than queueing one write per key.

A failed background write goes to the cache logger and does not raise.

## Settings

All three are read when the store is built. An invalid value raises `ArgumentError`.

| Variable | Default | Meaning |
|---|---|---|
| `RAILS_FAST_CACHE_THREADS` | 3 | Number of lanes, one thread each. A key always lands on the same lane. |
| `RAILS_FAST_CACHE_MAX_QUEUE` | 100 | Pending writes per lane. A full lane blocks the writer until it has room. |
| `RAILS_FAST_CACHE_EXIT_TIMEOUT` | 10 | Seconds each store waits for its queued writes when the process exits. |

## Flushing and exit

Each store flushes its queued writes when the process exits, for up to `RAILS_FAST_CACHE_EXIT_TIMEOUT` seconds. The store drops the writes still pending after that and logs an error. `exit!` and `SIGKILL` skip the flush.

`flush(timeout = nil)` waits for queued writes and returns `true` when they finished in time. `shutdown` flushes and stops the threads; writes after it are synchronous.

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
