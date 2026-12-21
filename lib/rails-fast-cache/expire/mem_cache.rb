# frozen_string_literal: true

module RailsFastCache
  module Expire
    module MemCache
      private

      def rails_fast_cache_decodable(keys, options)
        payloads = rescue_error_with({}) { @data.with { |client| client.get_multi(keys) } }
        keys.select { |key| deserialize_entry(payloads[key], **options) }
      end
    end
  end
end
