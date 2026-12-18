#!/usr/bin/env ruby
# frozen_string_literal: true

require 'securerandom'
require_relative '../lib/rails-fast-cache'

URL = ENV.fetch('REDIS_URL', 'redis://localhost:6379/0')
RUNS = Integer(ENV.fetch('RUNS', 7))
ROUNDS = Integer(ENV.fetch('ROUNDS', 20))
KEYS = Array.new(50) { |index| "key_#{index}" }
BURST = KEYS.first(5)
MULTI = KEYS.first(10)
PAYLOADS = {
  'small hash, 60 B' => { id: 42, name: 'widget', price: 19.99, tags: %w[a b c] },
  'time and 4 KB of hex' => { time: Time.now.round, string: SecureRandom.hex(2048) },
  'HTML fragment, 20 KB' => Array.new(320) { |index| %(<li class="card"><a href="/p/#{index}">Product</a></li>) }.join
}.freeze

ActiveSupport::Cache.format_version = 7.1

def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

def microseconds_per_call(calls)
  started = now
  yield
  (now - started) * 1_000_000 / calls
end

def median(numbers) = numbers.sort[numbers.size / 2]

def flush(store) = store.respond_to?(:rails_fast_cache_lanes) && store.flush

def seed(store, data)
  KEYS.each { |key| store.write(key, data) }
  flush(store)
  KEYS.each { |key| raise "#{store.options[:namespace]} lost #{key}" unless store.read(key) == data }
end

def read(store) = microseconds_per_call(KEYS.size * ROUNDS) { ROUNDS.times { KEYS.each { |key| store.read(key) } } }

def read_multi(store) = microseconds_per_call(ROUNDS * 5) { (ROUNDS * 5).times { store.read_multi(*MULTI) } }

def fetch_multi(store, data)
  microseconds_per_call(ROUNDS * 5) { (ROUNDS * 5).times { store.fetch_multi(*MULTI) { data } } }
end

def write(store, data)
  median(Array.new(ROUNDS * 4) do
    microseconds_per_call(BURST.size) { BURST.each { |key| store.write(key, data) } }.tap { flush(store) }
  end)
end

def write_until_stored(store, data)
  microseconds_per_call(KEYS.size * ROUNDS) do
    ROUNDS.times { |round| KEYS.each { |key| store.write("#{key}_#{round}", data) } }
    flush(store)
  end
end

def report(label, results)
  puts label
  baseline = median(results.values.first)
  results.each do |side, numbers|
    puts format('  %-28<side>s %9.2<median>f us  range %9.2<min>f-%-9.2<max>f %7.1<ratio>fx',
                side:, median: median(numbers), min: numbers.min, max: numbers.max, ratio: baseline / median(numbers))
  end
end

stores = {
  'rails' => ActiveSupport::Cache::RedisCacheStore.new(url: URL, namespace: 'rfc_bench_rails'),
  'rails-fast-cache' => RailsFastCache.store(:redis_cache_store, url: URL, namespace: 'rfc_bench_fast'),
  'rails-fast-cache, near cache' =>
    RailsFastCache.store(:redis_cache_store, url: URL, namespace: 'rfc_bench_near', near_cache: { expires_in: 60 })
}

puts "#{RUBY_DESCRIPTION}\nactivesupport #{ActiveSupport::VERSION::STRING}, #{URL}, #{RUNS} runs"

PAYLOADS.each do |name, data|
  stores.each_value { |store| seed(store, data) }
  results = Hash.new { |operations, operation| operations[operation] = Hash.new { |sides, side| sides[side] = [] } }
  RUNS.times do
    stores.each do |side, store|
      results['read'][side] << read(store)
      results['read_multi, 10 keys'][side] << read_multi(store)
      results['fetch_multi, 10 keys'][side] << fetch_multi(store, data)
      results['write, caller'][side] << write(store, data)
      results['write, until stored'][side] << write_until_stored(store, data)
    end
  end
  results.each { |operation, sides| report("#{name}: #{operation}", sides) }
end

stores.each_value do |store|
  store.delete_matched('*')
  store.shutdown if store.respond_to?(:shutdown)
end
