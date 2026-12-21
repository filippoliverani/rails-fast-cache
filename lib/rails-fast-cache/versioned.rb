# frozen_string_literal: true

require 'securerandom'

module RailsFastCache
  module Versioned
    REVALIDATE_AFTER = 5
    Copy = Data.define(:version, :value, :checked_at) do
      def fresh?(revalidate_after) = Time.now.to_f - checked_at < revalidate_after
    end

    def self.extended(store)
      super
      store.instance_variable_set(:@rails_fast_cache_copies, {})
      store.instance_variable_set(:@rails_fast_cache_copies_lock, Mutex.new)
    end

    def fetch_versioned(name, options = nil, &)
      scope = options.to_h.slice(:namespace)
      copy = rails_fast_cache_copy(name, scope)
      return copy.value if copy&.fresh?(options&.fetch(:revalidate_after, nil) || REVALIDATE_AFTER)

      rails_fast_cache_revalidate(name, scope, copy, options, &).value
    end

    def bump_version(name, options = nil)
      scope = options.to_h.slice(:namespace)
      previous = read([name, 'version'], scope)
      bumped = write([name, 'version'], SecureRandom.hex(8), **scope, sync: true, expires_in: nil)
      delete([name, previous], scope) if previous && bumped
      rails_fast_cache_keep_copy(name, scope, nil)
      bumped
    end

    private

    def rails_fast_cache_revalidate(name, scope, copy, options, &)
      checked_at = Time.now.to_f
      version = rails_fast_cache_version(name, scope) || copy&.version || SecureRandom.hex(8)
      value = copy&.version == version ? copy.value : rails_fast_cache_load(name, version, options, &)
      rails_fast_cache_keep_copy(name, scope, Copy.new(version:, value:, checked_at:))
    end

    def rails_fast_cache_version(name, scope) = read([name, 'version'], scope) || rails_fast_cache_publish(name, scope)

    def rails_fast_cache_publish(name, scope)
      version = SecureRandom.hex(8)
      written = write([name, 'version'], version, **scope, unless_exist: true, expires_in: nil)
      written ? version : read([name, 'version'], scope)
    end

    def rails_fast_cache_load(name, version, options, &)
      Ractor.make_shareable(fetch([name, version], options&.except(:revalidate_after), &), copy: true)
    end

    def rails_fast_cache_copy(name, scope)
      @rails_fast_cache_copies_lock.synchronize { @rails_fast_cache_copies[[name, scope]] }
    end

    def rails_fast_cache_keep_copy(name, scope, copy)
      @rails_fast_cache_copies_lock.synchronize { @rails_fast_cache_copies[[name, scope]] = copy }
    end
  end
end
