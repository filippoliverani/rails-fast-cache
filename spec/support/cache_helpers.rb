# frozen_string_literal: true

module CacheHelpers
  module RecordCommands
    def call(command, config)
      config.custom[:commands] << command.first
      super
    end

    def call_pipelined(commands, config)
      config.custom[:commands].concat(commands.map(&:first))
      super
    end
  end

  def recording_redis_store(commands, **)
    RailsFastCache.store(:redis_cache_store, middlewares: [RecordCommands], custom: { commands: }, **)
  end

  def unreachable_redis_store(**)
    RailsFastCache.store(:redis_cache_store, url: 'redis://127.0.0.1:1', error_handler: ->(**) {}, **)
  end

  def land_slowly(store)
    land = lambda do |writes|
      sleep 0.2
      store.rails_fast_cache_land(writes)
    end
    store.rails_fast_cache_lanes = RailsFastCache::Lanes.new(count: 1, max_queue: 10, handler: land)
  end
end

RSpec.configure { |config| config.include CacheHelpers }
