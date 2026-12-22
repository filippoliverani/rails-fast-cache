# frozen_string_literal: true

require 'active_support'
require 'active_support/core_ext'

require_relative 'rails-fast-cache/async_writes/landing'
require_relative 'rails-fast-cache/async_writes'
require_relative 'rails-fast-cache/brotli_compressor'
require_relative 'rails-fast-cache/circuit_breaker'
require_relative 'rails-fast-cache/coalesce'
require_relative 'rails-fast-cache/expire'
require_relative 'rails-fast-cache/expire/memory'
require_relative 'rails-fast-cache/expire/mem_cache'
require_relative 'rails-fast-cache/expire/null'
require_relative 'rails-fast-cache/expire/redis'
require_relative 'rails-fast-cache/expire/redis_fallback'
require_relative 'rails-fast-cache/expire/redis_distributed'
require_relative 'rails-fast-cache/expire/redis_scan'
require_relative 'rails-fast-cache/fetch_multi'
require_relative 'rails-fast-cache/jitter'
require_relative 'rails-fast-cache/lanes'
require_relative 'rails-fast-cache/near_cache'
require_relative 'rails-fast-cache/versioned'

module RailsFastCache
  autoload :ExpireJob, 'rails-fast-cache/expire_job'

  OWN_CODER = %i[memory_store null_store].freeze
  OPTIONS = { near_cache: nil, expires_in_jitter: 0, coalesce: true, circuit_breaker: nil, async_writes: true }.freeze

  def self.store(name, *parameters, **options)
    own = OPTIONS.merge(options.extract!(*OPTIONS.keys))
    store = ActiveSupport::Cache.lookup_store(name, *parameters, **store_options(name, options))
    extend_expire(store, name)
    extend_circuit_breaker(store, own[:circuit_breaker]) if own[:circuit_breaker]
    extend_async_writes(store, own)
    extend_reads(store, own)
    at_exit { store.rails_fast_cache_flush_at_exit }
    store
  end

  def self.store_options(name, options)
    return options if options.key?(:coder) || OWN_CODER.include?(name)

    options[:compressor] ||= BrotliCompressor
    options[:serializer] ||= :message_pack
    options
  end

  def self.extend_expire(store, name)
    store.extend(Expire)
    extend_expire_redis(store) if store.respond_to?(:redis)
    store.extend(Expire::Memory) if name == :memory_store
    store.extend(Expire::MemCache) if name == :mem_cache_store
    store.extend(Expire::Null) if name == :null_store
  end

  def self.extend_expire_redis(store)
    return store.extend(Expire::RedisDistributed) unless single_node_redis?(store)

    store.extend(Expire::RedisScan)
    store.extend(Expire::Redis.patchable?(store) ? Expire::Redis : Expire::RedisFallback)
  end

  def self.single_node_redis?(store)
    store.respond_to?(:redis) && !store.redis.then { |client| client.respond_to?(:nodes) }
  end

  def self.extend_circuit_breaker(store, options)
    raise ArgumentError, 'circuit_breaker needs a single-node :redis_cache_store' unless single_node_redis?(store)

    store.extend(CircuitBreaker::Redis).rails_fast_cache_breaker = CircuitBreaker.new(**options)
  end

  def self.extend_async_writes(store, own)
    store.extend(AsyncWrites)
    store.rails_fast_cache_lanes = Lanes.from_env(handler: store.method(:rails_fast_cache_land))
    store.rails_fast_cache_jitter = Jitter.new(own[:expires_in_jitter])
    store.rails_fast_cache_async = false unless own[:async_writes]
  end

  def self.extend_reads(store, own)
    store.extend(Coalesce).rails_fast_cache_flights = Coalesce::Flights.new if own[:coalesce]
    store.extend(FetchMulti)
    store.extend(Versioned)
    store.extend(NearCache).rails_fast_cache_near = NearCache::Memory.new(**own[:near_cache]) if own[:near_cache]
  end
  private_class_method :store_options, :extend_expire, :extend_expire_redis, :single_node_redis?,
                       :extend_circuit_breaker, :extend_async_writes, :extend_reads
end
