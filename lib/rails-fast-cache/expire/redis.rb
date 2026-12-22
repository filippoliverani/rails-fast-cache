# frozen_string_literal: true

module RailsFastCache
  module Expire
    module Redis
      SIGNATURE = "\x00\x11".b
      EXPIRES_AT_OFFSET = 3
      PROBE_EXPIRES_AT = [12.5].pack('E').freeze
      SCRIPT = <<~LUA
        local now = tonumber(ARGV[1])
        local ttl = tonumber(ARGV[3])
        local version = tonumber(ARGV[5]) or redis.REDIS_VERSION_NUM or 0
        local values = redis.call('MGET', unpack(KEYS))
        local live, seen, writes = {}, {}, {}
        for index, key in ipairs(KEYS) do
          local value = values[index]
          if not seen[key] and value and #value >= 11 and string.sub(value, 1, 2) == ARGV[4] then
            local expires_at = struct.unpack('<d', string.sub(value, 4, 11))
            if expires_at < 0 or expires_at > now then
              seen[key] = true
              live[#live + 1] = key
              if version >= 0x080400 then
                writes[#writes + 1] = key
                writes[#writes + 1] = string.sub(value, 1, 3) .. ARGV[2] .. string.sub(value, 12)
              end
            end
          end
        end
        local rewritten = false
        if #writes > 0 then
          writes[#writes + 1] = 'KEEPTTL'
          local reply = redis.pcall('MSETEX', #live, unpack(writes))
          rewritten = type(reply) ~= 'table' or not reply.err
        end
        for _, key in ipairs(live) do
          if not rewritten then redis.call('SETRANGE', key, 3, ARGV[2]) end
          if version >= 0x070000 then
            redis.call('PEXPIRE', key, ttl, 'LT')
          else
            local left = redis.call('PTTL', key)
            if left < 0 or left > ttl then redis.call('PEXPIRE', key, ttl) end
          end
        end
        return #live
      LUA
      DELETE_SCRIPT = <<~LUA
        local deleted = 0
        for _, key in ipairs(KEYS) do
          if redis.call('GETRANGE', key, 0, 1) == ARGV[1] then deleted = deleted + redis.call('UNLINK', key) end
        end
        return deleted
      LUA

      def self.patchable?(store)
        payload = store.send(:serialize_entry, ActiveSupport::Cache::Entry.new('probe', expires_in: 60, version: 'v')).b
        return false unless payload.start_with?(SIGNATURE)

        payload[EXPIRES_AT_OFFSET, 8] = PROBE_EXPIRES_AT
        entry = store.send(:deserialize_entry, payload)
        [entry.expires_at].pack('E') == PROBE_EXPIRES_AT && entry.value == 'probe' && entry.version == 'v'
      rescue StandardError
        false
      end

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
    end
  end
end
