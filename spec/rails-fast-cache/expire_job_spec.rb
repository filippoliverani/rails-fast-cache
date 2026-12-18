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
