# frozen_string_literal: true

module RailsFastCache
  module NearCache
    class Memory < ActiveSupport::Cache::MemoryStore
      attr_reader :changes

      def initialize(expires_in:, **options)
        unless expires_in.is_a?(Numeric) && expires_in.positive?
          raise ArgumentError, "near_cache expires_in must be a positive number, got #{expires_in.inspect}"
        end

        super(options.merge(expires_in:))
        @changes = 0
      end

      def fresh_entry(key)
        entry = read_entry(key)
        ActiveSupport::Cache::Entry.new(entry.value, version: entry.version) unless entry.nil? || entry.expired?
      end

      def keep(key, entry)
        synchronize do
          @changes += 1
          put(key, entry)
        end
      end

      def fill(key, entry, since)
        synchronize { put(key, entry) if since == changes }
      end

      def delete_entry(key, **options)
        synchronize do
          @changes += 1
          super
        end
      end

      def clear(...)
        synchronize do
          @changes += 1
          super
        end
      end

      private

      def put(key, entry)
        expires_at = [entry.expires_at, Time.now.to_f + options[:expires_in]].compact.min
        write_entry(key, ActiveSupport::Cache::Entry.new(entry.value, expires_at:, version: entry.version))
      rescue TypeError, ActiveSupport::Cache::DeserializationError
        delete_entry(key)
      end
    end

    attr_accessor :rails_fast_cache_near

    def read(name, options = nil) = super(name, rails_fast_cache_versioned(name, options))
    def fetch(name, options = nil, &) = super(name, rails_fast_cache_versioned(name, options), &)
    def exist?(name, options = nil) = super(name, rails_fast_cache_versioned(name, options))

    def write(name, value, options = nil)
      super.tap { |written| rails_fast_cache_keep_near(name, value, options) if written }
    end

    def write_multi(hash, options = nil)
      super.tap do |written|
        hash.each { |name, value| rails_fast_cache_keep_near(name, value, options) } if written
      end
    end

    def delete(name, options = nil)
      super.tap { rails_fast_cache_delete_near(name, options) }
    end

    def delete_multi(names, options = nil)
      super.tap { names.each { |name| rails_fast_cache_delete_near(name, options) } }
    end

    def increment(name, *args, **options)
      super.tap { rails_fast_cache_delete_near(name, args[1] || options) }
    end

    def decrement(name, *args, **options)
      super.tap { rails_fast_cache_delete_near(name, args[1] || options) }
    end

    def clear(...) = super.tap { rails_fast_cache_near.clear }
    def delete_matched(...) = super.tap { rails_fast_cache_near.clear }

    private

    def rails_fast_cache_expire_entries(keys, options)
      super.tap { keys.each { |key| rails_fast_cache_near.delete_entry(key) } }
    end

    def read_entry(key, **options)
      return super unless options.key?(:version)

      since = rails_fast_cache_near.changes
      near = rails_fast_cache_near.fresh_entry(key)
      return near if near && !near.mismatched?(options[:version])

      super.tap { |entry| rails_fast_cache_near.fill(key, entry, since) if entry && !entry.expired? }
    end

    def read_multi_entries(names, **options)
      since = rails_fast_cache_near.changes
      near = rails_fast_cache_near_hits(names, options)
      return near if near.size == names.size

      backend = super(names - near.keys, **options)
      backend.each { |name, value| rails_fast_cache_fill_near(name, value, options, since) }
      near.merge!(backend)
    end

    def rails_fast_cache_versioned(name, options)
      merged = merged_options(options)
      merged.merge(version: normalize_version(name, merged))
    end

    def rails_fast_cache_near_hits(names, options)
      names.each_with_object({}) do |name, hits|
        entry = rails_fast_cache_near_hit(name, options)
        hits[name] = entry.value if entry
      end
    end

    def rails_fast_cache_near_hit(name, options)
      entry = rails_fast_cache_near.fresh_entry(normalize_key(name, options))
      entry unless entry&.mismatched?(normalize_version(name, options))
    end

    def rails_fast_cache_keep_near(name, value, options)
      merged = merged_options(options)
      value = rails_fast_cache_as_stored(value, merged) if merged[:raw]
      rails_fast_cache_near.keep(*rails_fast_cache_near_entry(name, value, merged))
    end

    def rails_fast_cache_as_stored(value, options)
      payload = serialize_entry(ActiveSupport::Cache::Entry.new(value), **options, compress: false)
      deserialize_entry(payload, **options).value
    end

    def rails_fast_cache_fill_near(name, value, options, since)
      rails_fast_cache_near.fill(*rails_fast_cache_near_entry(name, value, options), since)
    end

    def rails_fast_cache_near_entry(name, value, options)
      merged = merged_options(options)
      entry = ActiveSupport::Cache::Entry.new(value, **merged, version: normalize_version(name, merged))
      [normalize_key(name, merged), entry]
    end

    def rails_fast_cache_delete_near(name, options)
      rails_fast_cache_near.delete_entry(normalize_key(name, merged_options(options)))
    end
  end
end
