# frozen_string_literal: true

module RailsFastCache
  class Jitter
    CEILING = :rails_fast_cache_expires_in_ceiling
    EXACT = :rails_fast_cache_expires_at

    def initialize(ratio)
      unless ratio.is_a?(Numeric) && (0...1).cover?(ratio)
        raise ArgumentError, "expires_in_jitter must be a number in 0...1, got #{ratio.inspect}"
      end

      @ratio = ratio
    end

    def mark_exact(options, call_options)
      call_options&.key?(:expires_at) ? options.merge(EXACT => true) : options
    end

    def apply(options)
      return options.except(EXACT) if options.key?(EXACT)

      expires_in = options[:expires_in]
      return options if @ratio.zero? || !expires_in

      options.merge(expires_in: expires_in * (1 + Random.rand(-@ratio..@ratio)), CEILING => expires_in * (1 + @ratio))
    end

    def lane_options(options)
      return options unless options.key?(CEILING)

      options.except(CEILING).merge(expires_in: options[CEILING])
    end
  end
end
