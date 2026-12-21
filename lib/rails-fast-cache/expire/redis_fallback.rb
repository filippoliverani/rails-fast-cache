# frozen_string_literal: true

module RailsFastCache
  module Expire
    module RedisFallback
      private

      def rails_fast_cache_decodable(keys, options)
        failsafe(:read_multi_entries, returning: []) do
          redis.then { |client| rails_fast_cache_decodable_on(client, keys, options) }
        end
      end

      def rails_fast_cache_decodable_on(client, keys, options)
        keys.zip(client.mget(*keys)).filter_map { |key, payload| key if deserialize_entry(payload, **options) }
      end
    end
  end
end
