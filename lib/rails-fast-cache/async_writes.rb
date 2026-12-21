# frozen_string_literal: true

module RailsFastCache
  module AsyncWrites
    NOT_BACKENDS = [ActiveSupport::Cache::Strategy::LocalCache, ActiveSupport::Cache::NullStore].freeze
    Write = Data.define(:payload, :options)

    attr_accessor :rails_fast_cache_lanes, :rails_fast_cache_jitter

    def write(name, value, options = nil)
      merged = rails_fast_cache_merged_options(options)
      key = normalize_key(name, merged)
      if merged[:sync] || merged[:unless_exist] || !rails_fast_cache_async?
        rails_fast_cache_lanes.wait(key)
        written = super(name, value, merged.except(:sync))
        return merged[:sync] ? written.present? : written
      end

      instrument(:write, key, merged) { rails_fast_cache_post(name, value, merged) }
      true
    end

    def write_multi(hash, options = nil)
      merged = rails_fast_cache_merged_options(options)
      return super(hash, merged) unless rails_fast_cache_async?
      return hash if hash.empty?

      normalized = hash.transform_keys { |name| normalize_key(name, merged) }
      return rails_fast_cache_post_multi(hash, normalized, merged) if hash.size <= rails_fast_cache_lanes.capacity

      normalized.each_key { |key| rails_fast_cache_lanes.wait(key) }
      super(hash, merged)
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
    def expire_matched_page(...) = rails_fast_cache_lanes.flush && super

    def flush(timeout = nil) = rails_fast_cache_lanes.flush(timeout)
    def shutdown = rails_fast_cache_lanes.shutdown

    def rails_fast_cache_flush_at_exit
      timeout = rails_fast_cache_lanes.exit_timeout
      return if flush(timeout)

      logger&.error("[rails-fast-cache] queued writes still pending after #{timeout}s at exit were dropped")
    end

    def rails_fast_cache_land(writes)
      writes.chunk_while { |(_, earlier), (_, later)| earlier.options == later.options }.each do |chunk|
        rails_fast_cache_land_chunk(chunk, chunk.first.last.options)
      rescue StandardError => e
        logger&.error("[rails-fast-cache] async write failed: #{e.class}: #{e.message}")
      end
    end

    private

    def rails_fast_cache_expire_entries(keys, options)
      keys.each { |key| rails_fast_cache_lanes.wait(key) }
      super
    end

    def rails_fast_cache_land_chunk(chunk, options)
      if chunk.one?
        key, write = chunk.first
        write_serialized_entry(key, rails_fast_cache_compress(write.payload, options), **options)
      else
        write_multi_entries(chunk.to_h { |key, write| [key, deserialize_entry(write.payload, **options)] }, **options)
      end
    end

    def rails_fast_cache_async?
      return @rails_fast_cache_async if defined?(@rails_fast_cache_async)

      implementation = method(:write_serialized_entry)
      implementation = implementation.super_method while NOT_BACKENDS.include?(implementation&.owner)
      @rails_fast_cache_async = !implementation.nil?
    rescue NameError
      @rails_fast_cache_async = false
    end

    def merged_options(call_options) = rails_fast_cache_jitter.mark_exact(super, call_options)

    def rails_fast_cache_merged_options(options) = rails_fast_cache_jitter.apply(merged_options(options))

    def rails_fast_cache_wait(name, options) = rails_fast_cache_lanes.wait(normalize_key(name, merged_options(options)))

    def rails_fast_cache_post_multi(hash, normalized, options)
      instrument_multi(:write_multi, normalized, options) do
        hash.each { |name, value| rails_fast_cache_post(name, value, options) }
      end
      hash
    end

    def rails_fast_cache_post(name, value, options)
      key = normalize_key(name, options)
      entry = ActiveSupport::Cache::Entry.new(value, **options, version: normalize_version(name, options))
      payload = serialize_entry(entry, **options, compress: false)
      local_cache&.write_entry(key, payload) if respond_to?(:local_cache, true)
      rails_fast_cache_lanes.post(key, Write.new(payload, rails_fast_cache_jitter.lane_options(options)))
    end

    def rails_fast_cache_compress(payload, options)
      return payload unless options[:compress] && payload.bytesize >= options[:compress_threshold]

      serialize_entry(deserialize_entry(payload, **options), **options)
    end
  end
end
