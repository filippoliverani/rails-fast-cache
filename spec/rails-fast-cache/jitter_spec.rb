# frozen_string_literal: true

require 'active_support/testing/time_helpers'
require 'spec_helper'

describe RailsFastCache::Jitter do
  include ActiveSupport::Testing::TimeHelpers

  let(:store) { RailsFastCache.store(:redis_cache_store, namespace: 'jitter', expires_in_jitter: 0.5) }

  before do
    allow(Random).to receive(:rand).and_return(-0.5, 0.5)
    store.clear
  end

  after do
    travel_back
    store.shutdown
  end

  def write_two(expires_in: 100)
    store.write('short', 'v', expires_in:)
    store.write('long', 'v', expires_in:)
    store.flush
  end

  def pttl(key) = store.redis.then { |client| client.pttl("jitter:#{key}") }

  describe '.store' do
    it 'rejects a ratio of 1 or more' do
      expect { RailsFastCache.store(:memory_store, expires_in_jitter: 1) }.to raise_error(ArgumentError)
    end
  end

  describe '#write' do
    it 'expires an entry before expires_in when the draw is negative' do
      write_two
      travel 75.seconds

      expect(store.read('short')).to be_nil
    end

    it 'keeps an entry past expires_in when the draw is positive' do
      write_two
      travel 75.seconds

      expect(store.read('long')).to eq('v')
    end

    it 'keeps every entry in the backend until the ceiling' do
      write_two

      expect([pttl('short'), pttl('long')]).to all(be_between(149_000, 150_000))
    end

    it 'leaves an explicit expires_at alone' do
      store.write('exact', 'v', expires_at: 100.seconds.from_now)
      store.flush
      travel 75.seconds

      expect(store.read('exact')).to eq('v')
    end
  end

  describe '#fetch' do
    it 'leaves an explicit expires_at alone' do
      store.fetch('exact', expires_at: 100.seconds.from_now) { 'v' }
      store.flush
      travel 75.seconds

      expect(store.read('exact')).to eq('v')
    end
  end

  describe '#fetch_multi' do
    it 'leaves an explicit expires_at alone' do
      store.fetch_multi('exact', expires_at: 100.seconds.from_now) { 'v' }
      store.flush
      travel 75.seconds

      expect(store.read('exact')).to eq('v')
    end
  end

  context 'with a MemoryStore' do
    let(:store) { RailsFastCache.store(:memory_store, expires_in_jitter: 0.5) }

    it 'expires an entry before expires_in when the draw is negative' do
      write_two
      travel 75.seconds

      expect(store.read('short')).to be_nil
    end
  end

  context 'without expires_in_jitter' do
    let(:store) { RailsFastCache.store(:memory_store) }

    it 'expires an entry exactly after expires_in' do
      store.write('k', 'v', expires_in: 100)
      travel 99.seconds

      expect(store.read('k')).to eq('v')
    end
  end
end
