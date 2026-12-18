# frozen_string_literal: true

require 'active_support'
require 'active_support/core_ext'

require_relative 'rails-fast-cache/async_writes'
require_relative 'rails-fast-cache/brotli_compressor'
require_relative 'rails-fast-cache/lanes'
require_relative 'rails-fast-cache/near_cache'

module RailsFastCache
  def self.store(name, *parameters, near_cache: nil, **options)
    unless options.key?(:coder)
      options[:compressor] ||= BrotliCompressor unless name == :memory_store
      options[:serializer] ||= :message_pack
    end

    store = ActiveSupport::Cache.lookup_store(name, *parameters, **options)
    store.extend(AsyncWrites)
    store.rails_fast_cache_lanes = Lanes.from_env(handler: store.method(:rails_fast_cache_land))
    store.extend(NearCache).rails_fast_cache_near = NearCache::Memory.new(**near_cache) if near_cache
    at_exit { store.rails_fast_cache_flush_at_exit }
    store
  end
end
