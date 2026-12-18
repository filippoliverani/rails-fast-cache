#!/usr/bin/env ruby
# frozen_string_literal: true

require 'socket'
require_relative '../lib/rails-fast-cache'

URL = ENV.fetch('REDIS_URL', 'redis://localhost:6379/0')
THREADS = 20
COMPUTE = 0.05
OUTAGE_READS = 8

def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
def milliseconds(started) = ((now - started) * 1000).round

def build_store(namespace, coalesce:)
  RailsFastCache.store(:redis_cache_store, url: URL, namespace:, coalesce:).tap(&:clear)
end

def herd(runs)
  started = now
  Array.new(THREADS) { Thread.new { yield(-> { sleep(COMPUTE).tap { runs << 1 } }) } }.each(&:join)
  "#{runs.size} block runs in #{milliseconds(started)} ms"
end

def silent_server
  server = TCPServer.new('127.0.0.1', 0)
  sockets = []
  Thread.new { loop { sockets << server.accept } }
  server
end

def read_seconds(store)
  started = now
  store.read('outage')
  now - started
end

def median_microseconds(store, reads = 2000)
  Array.new(reads) { read_seconds(store) * 1_000_000 }.sort[reads / 2].round(1)
end

def outage(store)
  Array.new(OUTAGE_READS) { (read_seconds(store) * 1000).round }
end

def herds(coalesce:)
  store = build_store('benchmark_resilience', coalesce:)
  puts "herd, #{THREADS} threads fetch one cold key, coalesce: #{coalesce}: " \
       "#{herd(Queue.new) { |compute| store.fetch('k') { compute.call } }}"
  store.clear
  puts "multi herd, #{THREADS} threads fetch_multi three cold keys, coalesce: #{coalesce}: " \
       "#{herd(Queue.new) { |compute| store.fetch_multi('a', 'b', 'c') { compute.call } }}"
  store.clear
  store.shutdown
end

herds(coalesce: false)
herds(coalesce: true)

silent_url = "redis://127.0.0.1:#{silent_server.addr[1]}/0"
silent = RailsFastCache.store(:redis_cache_store, url: silent_url)
puts "outage, ms per read without a breaker: #{outage(silent)}"
breaker = RailsFastCache.store(:redis_cache_store, url: silent_url,
                                                   circuit_breaker: { error_threshold: 3, error_timeout: 5 })
puts "outage, ms per read with a breaker: #{outage(breaker)}"
puts "outage, median us per read on an open circuit: #{median_microseconds(breaker)}"
