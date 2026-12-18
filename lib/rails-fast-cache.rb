# frozen_string_literal: true

require 'active_support'
require 'active_support/core_ext'

require_relative 'rails-fast-cache/async_writes'
require_relative 'rails-fast-cache/brotli_compressor'
require_relative 'rails-fast-cache/lanes'

module RailsFastCache
  # Returns the ActiveSupport cache store for these arguments, with MessagePack, Brotli and
  # ordered async writes. Queued writes get up to RAILS_FAST_CACHE_EXIT_TIMEOUT seconds at exit.
  def self.store(name, *parameters, **options)
    unless options.key?(:coder)
      options[:compressor] ||= BrotliCompressor unless name == :memory_store
      options[:serializer] ||= :message_pack
    end

    store = ActiveSupport::Cache.lookup_store(name, *parameters, **options)
    store.extend(AsyncWrites)
    store.rails_fast_cache_lanes = Lanes.from_env
    at_exit { store.rails_fast_cache_flush_at_exit }
    store
  end
end
