# frozen_string_literal: true

module RailsFastCache
  module Expire
    module RedisScan
      SCAN_COUNT = 1000

      private

      def rails_fast_cache_key_page(pattern, cursor)
        cursor, keys = redis.then { |client| client.scan(cursor || '0', match: pattern, count: SCAN_COUNT) }
        [cursor == '0' ? nil : cursor, keys]
      end
    end
  end
end
