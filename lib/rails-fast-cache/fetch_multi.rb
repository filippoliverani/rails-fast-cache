# frozen_string_literal: true

module RailsFastCache
  module FetchMulti
    def fetch_multi(*names, &)
      keys = names.dup
      options = keys.extract_options!
      return super unless block_given? && keys.any? && rails_fast_cache_race_condition?(options)

      rails_fast_cache_fetch_each(keys, options, &)
    end

    private

    def rails_fast_cache_race_condition?(options)
      merged = merged_options(options)
      !merged[:force] && merged[:race_condition_ttl].to_i.positive?
    end

    def rails_fast_cache_fetch_each(names, options)
      hits = rails_fast_cache_batch_read? ? read_multi(*names, options) : {}
      names.index_with { |name| hits.fetch(name) { fetch(name, options) { yield name } } }
    end

    def rails_fast_cache_batch_read?
      reader = self.class.instance_method(:read_multi_entries)
      reader = reader.super_method if reader.owner == ActiveSupport::Cache::Strategy::LocalCache
      reader.owner != ActiveSupport::Cache::Store
    end
  end
end
