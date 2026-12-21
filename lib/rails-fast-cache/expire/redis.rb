# frozen_string_literal: true

module RailsFastCache
  module Expire
    module Redis
      BATCH = 100
      SCAN_COUNT = 1000
      SIGNATURE = "\x00\x11".b
      EXPIRES_AT_OFFSET = 3
      PROBE_EXPIRES_AT = [12.5].pack('E').freeze
      SCRIPT = <<~LUA
        local expired = 0
        local now = tonumber(ARGV[1])
        local ttl = tonumber(ARGV[3])
        for _, key in ipairs(KEYS) do
          local head = redis.call('GETRANGE', key, 0, 10)
          if #head == 11 and string.sub(head, 1, 2) == ARGV[4] then
            local expires_at = struct.unpack('<d', string.sub(head, 4, 11))
            if expires_at < 0 or expires_at > now then
              redis.call('SETRANGE', key, 3, ARGV[2])
              local left = redis.call('PTTL', key)
              if left < 0 or left > ttl then redis.call('PEXPIRE', key, ttl) end
              expired = expired + 1
            end
          end
        end
        return expired
      LUA
      DELETE_SCRIPT = <<~LUA
        local deleted = 0
        for _, key in ipairs(KEYS) do
          if redis.call('GETRANGE', key, 0, 1) == ARGV[1] then deleted = deleted + redis.call('UNLINK', key) end
        end
        return deleted
      LUA

      def self.patchable?(store)
        return false unless store.respond_to?(:redis)
        return false if store.redis.then { |client| client.respond_to?(:nodes) }

        round_trips?(store)
      end

      def self.round_trips?(store)
        payload = store.send(:serialize_entry, ActiveSupport::Cache::Entry.new('probe', expires_in: 60, version: 'v')).b
        return false unless payload.start_with?(SIGNATURE)

        payload[EXPIRES_AT_OFFSET, 8] = PROBE_EXPIRES_AT
        entry = store.send(:deserialize_entry, payload)
        [entry.expires_at].pack('E') == PROBE_EXPIRES_AT && entry.value == 'probe' && entry.version == 'v'
      rescue StandardError
        false
      end
      private_class_method :round_trips?

      private

      def rails_fast_cache_mark_expired(keys, ttl, _options)
        now = Time.now.to_f
        argv = [now, [now].pack('E'), (ttl * 2000).ceil, SIGNATURE]
        keys.each_slice(BATCH).sum { |batch| redis.then { |client| client.eval(SCRIPT, keys: batch, argv:) } }
      end

      def rails_fast_cache_delete(keys, _options)
        failsafe(:delete_multi_entries, returning: 0) do
          keys.each_slice(BATCH).sum do |batch|
            redis.then { |client| client.eval(DELETE_SCRIPT, keys: batch, argv: [SIGNATURE]) }
          end
        end
      end

      def rails_fast_cache_key_page(pattern, cursor)
        cursor, keys = redis.then { |client| client.scan(cursor || '0', match: pattern, count: SCAN_COUNT) }
        [cursor == '0' ? nil : cursor, keys]
      end
    end
  end
end
