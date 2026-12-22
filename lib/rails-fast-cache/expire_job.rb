# frozen_string_literal: true

require 'active_job'

module RailsFastCache
  class ExpireJob < ActiveJob::Base
    include ActiveJob::Continuable

    def perform(*matchers, **options)
      matchers.each_with_index do |matcher, index|
        step(:"#{step_prefix}_#{index}") { |step| expire_pages(matcher, options, step) }
      end
    end

    private

    def expire_pages(matcher, options, step)
      loop do
        scanned = 0
        cursor, = cache_store.expire_matched_page(matcher, options, cursor: step.cursor) { scanned += 1 }
        step.set!(cursor) if cursor
        after_page(step, scanned)
        break unless cursor
      end
    end

    def after_page(_step, _scanned) = nil

    def step_prefix = 'expire'

    def cache_store = Rails.cache
  end
end
