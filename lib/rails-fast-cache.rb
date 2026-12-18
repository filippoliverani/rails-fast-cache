# frozen_string_literal: true

require 'active_support'
require 'active_support/core_ext'

require_relative 'rails-fast-cache/async_writes'
require_relative 'rails-fast-cache/brotli_compressor'
require_relative 'rails-fast-cache/expire'
require_relative 'rails-fast-cache/expire/memory'
require_relative 'rails-fast-cache/expire/redis'
require_relative 'rails-fast-cache/fetch_multi'
require_relative 'rails-fast-cache/jitter'
require_relative 'rails-fast-cache/lanes'
require_relative 'rails-fast-cache/near_cache'
require_relative 'rails-fast-cache/versioned'

module RailsFastCache
  autoload :ExpireJob, 'rails-fast-cache/expire_job'

  def self.store(name, *parameters, near_cache: nil, expires_in_jitter: 0, **options)
    store = ActiveSupport::Cache.lookup_store(name, *parameters, **store_options(name, options))
    extend_expire(store, name)
    extend_async_writes(store, expires_in_jitter)
    store.extend(FetchMulti)
    store.extend(Versioned)
    store.extend(NearCache).rails_fast_cache_near = NearCache::Memory.new(**near_cache) if near_cache
    at_exit { store.rails_fast_cache_flush_at_exit }
    store
  end

  def self.store_options(name, options)
    return options if options.key?(:coder)

    options[:compressor] ||= BrotliCompressor unless name == :memory_store
    options[:serializer] ||= :message_pack
    options
  end

  def self.extend_expire(store, name)
    store.extend(Expire)
    store.extend(Expire::Redis) if Expire::Redis.patchable?(store)
    store.extend(Expire::Memory) if name == :memory_store
  end

  def self.extend_async_writes(store, expires_in_jitter)
    store.extend(AsyncWrites)
    store.rails_fast_cache_lanes = Lanes.from_env(handler: store.method(:rails_fast_cache_land))
    store.rails_fast_cache_jitter = Jitter.new(expires_in_jitter)
  end
  private_class_method :store_options, :extend_expire, :extend_async_writes
end
