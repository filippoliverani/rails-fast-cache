# frozen_string_literal: true

require 'spec_helper'

describe RailsFastCache::FetchMulti do
  let(:store) { build_store }
  let(:other_process) { build_store }

  before do
    store.clear
    store.write_multi('a' => 'old', 'b' => 'old')
    store.flush
  end

  after do
    store.shutdown
    other_process.shutdown
  end

  def build_store = RailsFastCache.store(:redis_cache_store, namespace: 'fetch_multi')

  def read_elsewhere_during_fetch_multi(**options)
    seen = []
    store.fetch_multi('a', 'b', **options) { |name| seen << other_process.read(name, race_condition_ttl: 10) }
    seen
  end

  context 'with race_condition_ttl set on the store' do
    let(:store) { RailsFastCache.store(:redis_cache_store, namespace: 'fetch_multi', race_condition_ttl: 10) }

    it 'treats a Hash subclass passed last as a key, as Rails does' do
      key = Class.new(Hash).new.merge!('id' => 1)

      expect(store.fetch_multi('a', key) { 'new' }).to eq('a' => 'old', key => 'new')
    end
  end

  context 'with a MemoryStore' do
    let(:store) { RailsFastCache.store(:memory_store) }

    it 'serves the old values to other readers while it recomputes expired entries' do
      store.expire_multi(%w[a b], race_condition_ttl: 10)
      seen = []
      store.fetch_multi('a', 'b', race_condition_ttl: 10) { |name| seen << store.read(name, race_condition_ttl: 10) }

      expect(seen).to eq(%w[old old])
    end
  end

  describe '#fetch_multi' do
    it 'serves the old values to other readers while it recomputes expired entries' do
      store.expire_multi(%w[a b], race_condition_ttl: 10)

      expect(read_elsewhere_during_fetch_multi(race_condition_ttl: 10)).to eq(%w[old old])
    end

    it 'leaves other readers without a value when race_condition_ttl is not given' do
      store.expire_multi(%w[a b], race_condition_ttl: 10)

      expect(read_elsewhere_during_fetch_multi).to eq([nil, nil])
    end

    it 'runs the block only for the missing names' do
      store.delete('b')

      expect { |block| store.fetch_multi('a', 'b', race_condition_ttl: 10, &block) }.to yield_successive_args('b')
    end

    it 'returns hits and computed values in the order of the names' do
      store.write('a', 'cached')
      store.flush
      store.delete('b')
      fetched = store.fetch_multi('a', 'b', race_condition_ttl: 10) { 'computed' }

      expect(fetched.to_a).to eq([%w[a cached], %w[b computed]])
    end

    it 'returns a cached nil without running the block' do
      store.write('a', nil)
      store.flush

      expect(store.fetch_multi('a', race_condition_ttl: 10) { 'computed' }).to eq('a' => nil)
    end
  end
end
