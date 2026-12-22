# frozen_string_literal: true

require 'logger'
require 'spec_helper'

describe RailsFastCache::ExpireJob do
  let(:store) { RailsFastCache.store(:redis_cache_store, namespace: 'expire_job') }
  let(:adapter) { ActiveJob::Base.queue_adapter }
  let(:job_class) do
    cache = store
    stub_const('ExpireJobOnSpecStore', Class.new(described_class) { define_method(:cache_store) { cache } })
  end

  before do
    ActiveJob::Base.queue_adapter = :test
    ActiveJob::Base.logger = Logger.new(nil)
    store.clear
    store.write_multi(Array.new(3000) { |index| "views/#{index}" }.index_with('old').merge('other/x' => 'old'))
    store.flush
  end

  after { store.shutdown }

  def views_left = store.read_multi(*Array.new(3000) { |index| "views/#{index}" }).size

  def execute_next = ActiveJob::Base.execute(adapter.enqueued_jobs.shift)

  def recording(store, cursors)
    Object.new.tap do |recorder|
      recorder.define_singleton_method(:expire_matched_page) do |*args, **options, &block|
        cursors << options[:cursor]
        store.expire_matched_page(*args, **options, &block)
      end
    end
  end

  def prefixed_class(cache)
    stub_const('ExpireJobWithPrefix', Class.new(described_class) do
      define_method(:cache_store) { cache }
      define_method(:step_prefix) { 'reexpire' }
    end)
  end

  def interrupted_at(job, step, cursor)
    job.serialize.merge('continuation' => { 'completed' => [], 'current' => [step, cursor] })
  end

  describe '#perform' do
    it 'expires every key matching the glob' do
      job_class.perform_later('views*', race_condition_ttl: 10)
      execute_next

      expect(views_left).to eq(0)
    end

    it 'leaves the keys outside the glob alone' do
      job_class.perform_later('views*', race_condition_ttl: 10)
      execute_next

      expect(store.read('other/x')).to eq('old')
    end

    it 'expires every glob it receives' do
      job_class.perform_later('views*', 'other*', race_condition_ttl: 10)
      execute_next

      expect([views_left, store.read('other/x')]).to eq([0, nil])
    end
  end

  describe '#after_page' do
    let(:calls) { [] }

    def hooked_class(cache: store, hook: ->(step, scanned) { calls << [step.respond_to?(:checkpoint!), scanned] })
      stub_const('ExpireJobWithHook', Class.new(described_class) do
        define_method(:cache_store) { cache }
        define_method(:after_page) { |step, scanned| hook.call(step, scanned) }
      end)
    end

    def filtering(store)
      Object.new.tap do |filter|
        filter.define_singleton_method(:expire_matched_page) do |matcher, options = nil, cursor: nil, &counter|
          store.expire_matched_page(matcher, options, cursor:) do |key|
            (counter.nil? || counter.call(key)) && key.end_with?('1')
          end
        end
      end
    end

    def stop_and_checkpoint(step, _scanned)
      adapter.stopping = true
      step.checkpoint!
    end

    def forwarding(store, pages)
      Object.new.tap do |forwarder|
        forwarder.define_singleton_method(:expire_matched_page) do |*args, **options, &block|
          pages << args.first
          store.expire_matched_page(*args, **options, &block)
        end
      end
    end

    context 'with a memory store' do
      let(:store) { RailsFastCache.store(:memory_store) }

      before { store.write_multi('a/0' => 'old', 'a/1' => 'old', 'a/2' => 'old') }

      it 'calls the hook once per page with the step and the keys scanned' do
        hooked_class.perform_now('a/*', race_condition_ttl: 120)

        expect(calls).to eq([[true, 3]])
      end

      it 'lets an error raised by the hook propagate' do
        stub_const('ExpireJobSpecError', Class.new(StandardError))
        job = hooked_class(hook: ->(*) { raise ExpireJobSpecError })

        expect { job.perform_now('a/*', race_condition_ttl: 120) }.to raise_error(ExpireJobSpecError)
      end

      it 'expires only what a filtering store accepts' do
        hooked_class(cache: filtering(store)).perform_now('a/*', race_condition_ttl: 120)

        expect(store.read_multi('a/0', 'a/1', 'a/2').keys).to eq(%w[a/0 a/2])
      end

      it 'counts the keys a filtering store rejects' do
        hooked_class(cache: filtering(store)).perform_now('a/*', race_condition_ttl: 120)

        expect(calls.last).to eq([true, 3])
      end
    end

    context 'with a Redis store' do
      it 'scans every key matching the glob' do
        hooked_class.perform_now('views*', race_condition_ttl: 120)

        expect(calls.sum(&:last)).to eq(3000)
      end

      it 'calls the hook once per page' do
        pages = []
        hooked_class(cache: forwarding(store, pages)).perform_now('views*', race_condition_ttl: 120)

        expect(calls.size).to eq(pages.size)
      end

      it 'resumes on the next page when the hook checkpoints a stopping worker' do
        hooked_class(hook: method(:stop_and_checkpoint)).perform_later('views*', race_condition_ttl: 120)
        execute_next
        adapter.stopping = false

        expect(adapter.enqueued_jobs.first.dig('continuation', 'current')).to match(['expire_0', be_present])
      end
    end
  end

  describe '#step_prefix' do
    it 'resumes a walk serialized under the step name it returns' do
      cursors = []
      cursor = store.redis.then { |client| client.scan('0', match: 'expire_job:views*', count: 1000) }.first
      job = prefixed_class(recording(store, cursors)).new('views*', race_condition_ttl: 120)
      ActiveJob::Base.execute(interrupted_at(job, 'reexpire_0', cursor))

      expect(cursors.first).to eq(cursor)
    end
  end

  describe 'when the worker stops mid-walk' do
    before do
      job_class.perform_later('views*', race_condition_ttl: 10)
      adapter.stopping = true
      execute_next
      adapter.stopping = false
    end

    it 'enqueues the job again with the cursor of the next page' do
      expect(adapter.enqueued_jobs.first.dig('continuation', 'current')).to match(['expire_0', be_present])
    end

    it 'stops before the last page' do
      expect(views_left).to be_between(1, 2999)
    end

    it 'expires the rest of the keys when the job runs again' do
      execute_next

      expect(views_left).to eq(0)
    end
  end
end
