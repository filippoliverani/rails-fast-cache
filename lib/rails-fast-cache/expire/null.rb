# frozen_string_literal: true

module RailsFastCache
  module Expire
    module Null
      private

      def rails_fast_cache_key_page(_pattern, _cursor) = [nil, []]
    end
  end
end
