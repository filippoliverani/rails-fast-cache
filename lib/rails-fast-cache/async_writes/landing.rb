# frozen_string_literal: true

module RailsFastCache
  module AsyncWrites
    module Landing
      def rails_fast_cache_land(writes)
        writes.chunk_while { |(_, earlier), (_, later)| earlier.options == later.options }.each do |chunk|
          rails_fast_cache_land_chunk(chunk, chunk.first.last.options)
        rescue StandardError => e
          logger&.error("[rails-fast-cache] async write failed: #{e.class}: #{e.message}")
        end
      end

      private

      def rails_fast_cache_land_chunk(chunk, options)
        if chunk.one?
          key, write = chunk.first
          write_serialized_entry(key, rails_fast_cache_compress(write.payload, options), **options)
        else
          write_multi_entries(chunk.to_h { |key, write| [key, deserialize_entry(write.payload, **options)] }, **options)
        end
      end

      def rails_fast_cache_compress(payload, options)
        return payload unless options[:compress] && payload.bytesize >= options[:compress_threshold]

        serialize_entry(deserialize_entry(payload, **options), **options)
      end
    end
  end
end
