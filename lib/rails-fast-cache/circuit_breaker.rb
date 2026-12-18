# frozen_string_literal: true

module RailsFastCache
  class CircuitBreaker
    module Redis
      attr_accessor :rails_fast_cache_breaker

      def self.supports?(store)
        store.respond_to?(:failsafe, true) && !store.redis.then { |client| client.respond_to?(:nodes) }
      end

      private

      def failsafe(method, returning: nil, &block)
        return returning unless rails_fast_cache_breaker.admit?

        super { rails_fast_cache_watch(&block) }
      end

      def rails_fast_cache_watch
        yield.tap { rails_fast_cache_breaker.success }
      rescue ::Redis::BaseConnectionError
        rails_fast_cache_breaker.failure
        raise
      end
    end

    def initialize(error_threshold: 5, error_timeout: 5)
      unless error_threshold.is_a?(Integer) && error_threshold.positive? &&
             error_timeout.is_a?(Numeric) && error_timeout.positive?
        raise ArgumentError, 'circuit_breaker error_threshold must be a positive Integer and error_timeout ' \
                             "a positive number, got #{error_threshold.inspect} and #{error_timeout.inspect}"
      end

      @error_threshold = error_threshold
      @error_timeout = error_timeout
      @errors = 0
      @retry_at = nil
      @lock = Mutex.new
    end

    def admit?
      return true unless @retry_at

      @lock.synchronize do
        next true unless @retry_at

        now = Time.now.to_f
        next false if now < @retry_at

        @retry_at = now + @error_timeout
        true
      end
    end

    def success
      @lock.synchronize do
        @errors = 0
        @retry_at = nil
      end
    end

    def failure
      @lock.synchronize do
        @errors += 1
        @retry_at = Time.now.to_f + @error_timeout if @errors >= @error_threshold
      end
    end
  end
end
