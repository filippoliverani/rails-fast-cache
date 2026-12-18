# frozen_string_literal: true

require 'active_job'

module RailsFastCache
  class ExpireJob < ActiveJob::Base
    include ActiveJob::Continuable

    def perform(*matchers, **options)
      matchers.each_with_index do |matcher, index|
        step(:"expire_#{index}") { |step| expire_pages(matcher, options, step) }
      end
    end

    private

    def expire_pages(matcher, options, step)
      loop do
        cursor, = cache_store.expire_matched_page(matcher, options, cursor: step.cursor)
        break unless cursor

        step.set!(cursor)
      end
    end

    def cache_store = Rails.cache
  end
end
