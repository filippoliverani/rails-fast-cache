# frozen_string_literal: true

module RailsFastCache
  module Expire
    BATCH = 100

    def expire(name, options = nil)
      options = merged_options(options)
      rails_fast_cache_expire_entries([normalize_key(name, options)], options) == 1
    end

    def expire_multi(names, options = nil)
      options = merged_options(options)
      rails_fast_cache_expire_entries(names.map { |name| normalize_key(name, options) }, options)
    end

    def expire_matched(matcher, options = nil, &)
      cursor = nil
      total = 0
      loop do
        cursor, count = expire_matched_page(matcher, options, cursor:, &)
        total += count
        break unless cursor
      end
      total
    end

    def expire_matched_page(matcher, options = nil, cursor: nil)
      raise ArgumentError, "expire_matched needs a glob String, got #{matcher.inspect}" unless matcher.is_a?(String)

      options = merged_options(options)
      cursor, keys = rails_fast_cache_key_page(namespace_key(matcher, options), cursor)
      if block_given?
        prefix = namespace_key('', options)
        keys = keys.select { |key| yield key.delete_prefix(prefix) }
      end
      [cursor, rails_fast_cache_expire_entries(keys, options)]
    end

    private

    def rails_fast_cache_expire_entries(keys, options)
      ttl = options[:race_condition_ttl].to_i
      count = ttl.positive? ? rails_fast_cache_mark_expired(keys, ttl, options) : rails_fast_cache_delete(keys, options)
      keys.each { |key| local_cache&.delete_entry(key) } if respond_to?(:local_cache, true)
      count
    end

    def rails_fast_cache_mark_expired(keys, ttl, options)
      keys.count { |key| rails_fast_cache_expire_entry(key, ttl, options) }
    end

    def rails_fast_cache_delete(keys, options)
      keys.each_slice(BATCH).sum { |batch| delete_multi_entries(rails_fast_cache_decodable(batch, options), **options) }
    end

    def rails_fast_cache_decodable(keys, options)
      keys.select { |key| read_entry(key, **options) }
    end

    def rails_fast_cache_expire_entry(key, ttl, options)
      entry = read_entry(key, **options)
      return false if entry.nil? || entry.expired?

      entry.expires_at = Time.now.to_f
      write_entry(key, entry, **options, expires_in: ttl * 2)
    end

    def rails_fast_cache_key_page(_pattern, _cursor)
      raise NotImplementedError, "#{self.class.name} does not support expire_matched"
    end
  end
end
