# frozen_string_literal: true

module RailsFastCache
  # Extended onto an ActiveSupport cache store: writes serialize on the caller and land
  # in the background, in call order per key; other mutations wait for the key first.
  module AsyncWrites
    LOCAL_CACHE = ActiveSupport::Cache::Strategy::LocalCache

    attr_accessor :rails_fast_cache_lanes

    def write(name, value, options = nil)
      merged = merged_options(options)
      key = normalize_key(name, merged)
      if merged[:unless_exist] || !rails_fast_cache_async?
        rails_fast_cache_lanes.wait(key)
        return super
      end

      instrument(:write, key, merged) { rails_fast_cache_post(name, value, merged) }
      true
    end

    def write_multi(hash, options = nil)
      return super unless rails_fast_cache_async?
      return hash if hash.empty?

      merged = merged_options(options)
      normalized = hash.transform_keys { |name| normalize_key(name, merged) }
      return rails_fast_cache_post_multi(hash, normalized, merged) if hash.size <= rails_fast_cache_lanes.capacity

      normalized.each_key { |key| rails_fast_cache_lanes.wait(key) }
      super
    end

    def delete(name, options = nil)
      rails_fast_cache_wait(name, options)
      super
    end

    def delete_multi(names, options = nil)
      merged = merged_options(options)
      names.each { |name| rails_fast_cache_lanes.wait(normalize_key(name, merged)) }
      super
    end

    def increment(name, *args, **options)
      rails_fast_cache_wait(name, args[1] || options)
      super
    end

    def decrement(name, *args, **options)
      rails_fast_cache_wait(name, args[1] || options)
      super
    end

    def clear(...) = rails_fast_cache_lanes.flush && super
    def cleanup(...) = rails_fast_cache_lanes.flush && super
    def delete_matched(...) = rails_fast_cache_lanes.flush && super

    def flush(timeout = nil) = rails_fast_cache_lanes.flush(timeout)
    def shutdown = rails_fast_cache_lanes.shutdown

    # Registered with at_exit by RailsFastCache.store.
    def rails_fast_cache_flush_at_exit
      timeout = rails_fast_cache_lanes.exit_timeout
      return if flush(timeout)

      logger&.error("[rails-fast-cache] queued writes still pending after #{timeout}s at exit were dropped")
    end

    private

    # MemoryStore answers respond_to?(:write_serialized_entry, true) only because LocalCache
    # defines it and calls super, so look past LocalCache for a real implementation.
    def rails_fast_cache_async?
      return @rails_fast_cache_async if defined?(@rails_fast_cache_async)

      implementation = method(:write_serialized_entry)
      implementation = implementation.super_method while implementation&.owner == LOCAL_CACHE
      @rails_fast_cache_async = !implementation.nil?
    rescue NameError
      @rails_fast_cache_async = false
    end

    def rails_fast_cache_wait(name, options) = rails_fast_cache_lanes.wait(normalize_key(name, merged_options(options)))

    def rails_fast_cache_post_multi(hash, normalized, options)
      instrument_multi(:write_multi, normalized, options) do
        hash.each { |name, value| rails_fast_cache_post(name, value, options) }
      end
      hash
    end

    # Serializes on the calling thread, so later changes to the value do not reach the cache.
    def rails_fast_cache_post(name, value, options)
      key = normalize_key(name, options)
      entry = ActiveSupport::Cache::Entry.new(value, **options, version: normalize_version(name, options))
      payload = serialize_entry(entry, **options)
      local_cache&.write_entry(key, payload) if respond_to?(:local_cache, true)
      rails_fast_cache_lanes.post(key) do
        write_serialized_entry(key, payload, **options)
      rescue StandardError => e
        logger&.error("[rails-fast-cache] async write failed: #{e.class}: #{e.message}")
      end
    end
  end
end
