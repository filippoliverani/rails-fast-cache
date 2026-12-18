#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative '../lib/rails-fast-cache'

URL = ENV.fetch('REDIS_URL', 'redis://localhost:6379/0')
RUNS = 7
NAMES = Array.new(1000) { |index| "fragment_#{index}" }
FRAGMENT = Array.new(320) { |index| %(<li class="card"><a href="/p/#{index}">Product</a></li>) }.join

ActiveSupport::Cache.format_version = 7.1

def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

def seed(store)
  store.write_multi(NAMES.index_with { FRAGMENT })
  store.flush
end

def milliseconds(store)
  median = Array.new(RUNS) do
    seed(store)
    started = now
    yield
    (now - started) * 1000
  end.sort[RUNS / 2]
  median.round(1)
end

store = RailsFastCache.store(:redis_cache_store, url: URL, namespace: 'benchmark_expire')
store.clear
puts "expire_multi, ms per 1000 keys: #{milliseconds(store) { store.expire_multi(NAMES, race_condition_ttl: 120) }}"
puts "delete_multi, ms per 1000 keys: #{milliseconds(store) { store.delete_multi(NAMES) }}"
store.clear
store.shutdown
