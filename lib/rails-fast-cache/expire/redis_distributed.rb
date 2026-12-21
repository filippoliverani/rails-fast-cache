# frozen_string_literal: true

module RailsFastCache
  module Expire
    module RedisDistributed
      include RedisFallback

      private

      def rails_fast_cache_delete(keys, options)
        redis.then do |ring|
          keys.group_by { |key| ring.node_for(key) }.sum do |node, node_keys|
            node_keys.each_slice(BATCH).sum { |batch| rails_fast_cache_delete_on(node, batch, options) }
          end
        end
      end

      def rails_fast_cache_delete_on(node, keys, options)
        failsafe(:delete_multi_entries, returning: 0) do
          decodable = rails_fast_cache_decodable_on(node, keys, options)
          decodable.empty? ? 0 : node.unlink(*decodable)
        end
      end
    end
  end
end
