# frozen_string_literal: true

module RailsFastCache
  module Coalesce
    class Flights
      class Flight
        attr_reader :version, :leader

        def initialize(version)
          @version = version
          @leader = Thread.current
          @mutex = Mutex.new
          @landed = ConditionVariable.new
          @outcome = nil
        end

        def land(state, value)
          @mutex.synchronize do
            @outcome = [state, value]
            @landed.broadcast
          end
        end

        def wait
          @mutex.synchronize do
            @landed.wait(@mutex) until @outcome
            @outcome
          end
        end
      end
      private_constant :Flight

      def initialize
        @lock = Mutex.new
        @flights = {}
        @pid = Process.pid
      end

      def join(key, version, &)
        flight, own = board(key, version)
        return [lead(key, flight, &), true] if own
        return [yield, true] if flight.leader == Thread.current

        follow(key, version, flight, &)
      end

      def detach(key)
        @lock.synchronize { flights.delete(key) }
        nil
      end

      private

      def board(key, version)
        @lock.synchronize do
          flight = flights[key]
          next [flight, false] if flight && flight.version == version

          [flights[key] = Flight.new(version), true]
        end
      end

      def lead(key, flight)
        outcome = [:abandoned, nil]
        outcome = [:done, yield]
        outcome.last
      rescue StandardError => e
        outcome = [:failed, e]
        raise
      ensure
        land(key, flight, *outcome)
      end

      def land(key, flight, state, value)
        @lock.synchronize { flights.delete(key) if flights[key].equal?(flight) }
        flight.land(state, value)
      end

      def follow(key, version, flight, &)
        state, value = flight.wait
        case state
        when :done then [value, false]
        when :failed then raise value
        else join(key, version, &)
        end
      end

      def flights
        return @flights if @pid == Process.pid

        @pid = Process.pid
        @flights = {}
      end
    end

    attr_accessor :rails_fast_cache_flights

    def fetch_multi(*names, &)
      keys = names.dup
      options = merged_options(keys.extract_options!)
      return super unless block_given? && keys.any? && !options[:force]

      hits = read_multi(*keys, options)
      keys.index_with do |name|
        hits.fetch(name) do
          rails_fast_cache_coalesce(name, options) { rails_fast_cache_save(name, yield(name), options) }
        end
      end
    end

    def delete(name, options = nil)
      rails_fast_cache_flights.detach(normalize_key(name, merged_options(options)))
      super
    end

    def delete_multi(names, options = nil)
      merged = merged_options(options)
      names.each { |name| rails_fast_cache_flights.detach(normalize_key(name, merged)) }
      super
    end

    private

    def rails_fast_cache_expire_entries(keys, options)
      keys.each { |key| rails_fast_cache_flights.detach(key) }
      super
    end

    def save_block_result_to_cache(name, *rest)
      options = rest.last
      return super if options[:force]

      rails_fast_cache_coalesce(name, options) { super }
    end

    def rails_fast_cache_coalesce(name, options, &)
      value, led = rails_fast_cache_flights.join(normalize_key(name, options), normalize_version(name, options), &)
      led ? value : rails_fast_cache_as_hit(value, options)
    end

    def rails_fast_cache_as_hit(value, options)
      payload = serialize_entry(ActiveSupport::Cache::Entry.new(value), **options, compress: false)
      deserialize_entry(payload, **options).value
    end

    def rails_fast_cache_save(name, value, options)
      write(name, value, options) unless value.nil? && options[:skip_nil]
      value
    end
  end
end
