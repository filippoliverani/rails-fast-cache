#!/usr/bin/env ruby
# frozen_string_literal: true

require 'securerandom'

require_relative '../lib/rails-fast-cache'

URL = ENV.fetch('REDIS_URL', 'redis://localhost:6379/0')
MEMCACHE = ENV.fetch('MEMCACHE_SERVERS', 'localhost:11211')
RUNS = 7
NAMES = Array.new(1000) { |index| "fragment_#{index}" }
FRAGMENT = Array.new(320) { |index| %(<li class="card"><a href="/p/#{index}">Product</a></li>) }.join
STORED_10_KB = SecureRandom.hex(10_000)

ActiveSupport::Cache.format_version = 7.1

def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

def seed(store, value)
  store.write_multi(NAMES.index_with { value })
  store.flush
end

def milliseconds(store, value = FRAGMENT)
  median = Array.new(RUNS) do
    seed(store, value)
    started = now
    yield
    (now - started) * 1000
  end.sort[RUNS / 2]
  median.round(1)
end

store = RailsFastCache.store(:redis_cache_store, url: URL, namespace: 'benchmark_expire')
store.clear
puts "expire_multi, ms per 1000 keys: #{milliseconds(store) { store.expire_multi(NAMES, race_condition_ttl: 120) }}"
large_ms = milliseconds(store, STORED_10_KB) { store.expire_multi(NAMES, race_condition_ttl: 120) }
puts "expire_multi, 10 KB stored, ms per 1000 keys: #{large_ms}"
puts "delete_multi, ms per 1000 keys: #{milliseconds(store) { store.delete_multi(NAMES) }}"
puts "expire_multi without race_condition_ttl, ms per 1000 keys: #{milliseconds(store) { store.expire_multi(NAMES) }}"
coder = ActiveSupport::Cache::SerializerWithFallback::Marshal71WithFallback
fallback = RailsFastCache.store(:redis_cache_store, url: URL, namespace: 'benchmark_expire', coder:)
fallback_ms = milliseconds(fallback) { fallback.expire_multi(NAMES) }
puts "expire_multi without race_condition_ttl, custom coder, ms per 1000 keys: #{fallback_ms}"
fallback.shutdown
memcache = RailsFastCache.store(:mem_cache_store, MEMCACHE, namespace: 'benchmark_expire')
memcache_ms = milliseconds(memcache) { memcache.expire_multi(NAMES) }
puts "expire_multi without race_condition_ttl, Memcache, ms per 1000 keys: #{memcache_ms}"
memcache.delete_multi(NAMES)
memcache.shutdown
store.clear
store.shutdown
