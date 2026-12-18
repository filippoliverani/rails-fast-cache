# frozen_string_literal: true

module RailsFastCache
  module Expire
    module Memory
      private

      def rails_fast_cache_key_page(pattern, _cursor)
        [nil, synchronize { @data.keys }.select { |key| File.fnmatch?(pattern, key, File::FNM_DOTMATCH) }]
      end
    end
  end
end
