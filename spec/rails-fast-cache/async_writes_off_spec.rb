# frozen_string_literal: true

require 'active_support/testing/time_helpers'
require 'spec_helper'

describe RailsFastCache::AsyncWrites do
  include ActiveSupport::Testing::TimeHelpers

  after do
    travel_back
    store.shutdown if store.respond_to?(:shutdown)
  end

  def build_stock_store(name, **) = ActiveSupport::Cache.lookup_store(name, **)

  def build_gem_store(name, **)
    RailsFastCache.store(name, async_writes: false, near_cache: nil, circuit_breaker: nil, coalesce: false,
                               expires_in_jitter: 0, **)
  end

  def redis(command, name) = store.redis.then { |client| client.public_send(command, "async_writes_off:#{name}") }

  shared_examples 'a store that writes on the calling thread' do
    it 'returns true from write' do
      expect(store.write('k', 'v')).to be(true)
    end

    it 'returns false from write with unless_exist on an existing key' do
      store.write('k', 'v')

      expect(store.write('k', 'other', unless_exist: true)).to be(false)
    end

    it 'makes a value readable right after write' do
      store.write('k', 'v')

      expect(store.read('k')).to eq('v')
    end

    it 'makes the values readable right after write_multi' do
      store.write_multi('a' => 1, 'b' => 2)

      expect(store.read_multi('a', 'b')).to eq('a' => 1, 'b' => 2)
    end

    it 'returns true from delete of an existing key' do
      store.write('k', 'v')

      expect(store.delete('k')).to be(true)
    end

    it 'returns false from delete of a missing key' do
      expect(store.delete('missing')).to be(false)
    end

    it 'returns the block value from fetch on a miss' do
      expect(store.fetch('k') { 'v' }).to eq('v')
    end

    it 'makes the value of a fetch miss readable right after' do
      store.fetch('k') { 'v' }

      expect(store.read('k')).to eq('v')
    end

    it 'reads nil once expires_in has passed' do
      store.write('k', 'v', expires_in: 60)
      travel 61.seconds

      expect(store.read('k')).to be_nil
    end
  end

  shared_examples 'a Redis store that sets the TTL on the calling thread' do
    it 'sets the TTL of a write' do
      store.write('k', 'v', expires_in: 60)

      expect(redis(:pttl, 'k')).to be_between(59_000, 60_000)
    end

    it 'sets the TTL of a fetch miss' do
      store.fetch('k', expires_in: 45) { 'v' }

      expect(redis(:pttl, 'k')).to be_between(44_000, 45_000)
    end

    it 'sets no TTL without expires_in' do
      store.write('k', 'v')

      expect(redis(:ttl, 'k')).to eq(-1)
    end
  end

  context 'with a stock memory store' do
    let(:store) { build_stock_store(:memory_store) }

    it_behaves_like 'a store that writes on the calling thread'
  end

  context 'with a memory store and async_writes off' do
    let(:store) { build_gem_store(:memory_store) }

    it_behaves_like 'a store that writes on the calling thread'

    it 'keeps the option out of the store options' do
      expect(store.options).not_to have_key(:async_writes)
    end

    it 'expires the entries matching a glob' do
      store.write_multi('v/a' => 1, 'v/b' => 2)

      expect(store.expire_matched('v/*', race_condition_ttl: 120)).to eq(2)
    end
  end

  context 'with a stock Redis store' do
    let(:store) { build_stock_store(:redis_cache_store, namespace: 'async_writes_off') }

    before { store.clear }

    it_behaves_like 'a store that writes on the calling thread'
    it_behaves_like 'a Redis store that sets the TTL on the calling thread'
  end

  context 'with a Redis store and async_writes off' do
    let(:store) { build_gem_store(:redis_cache_store, namespace: 'async_writes_off') }

    before { store.clear }

    it_behaves_like 'a store that writes on the calling thread'
    it_behaves_like 'a Redis store that sets the TTL on the calling thread'

    it 'starts no thread' do
      expect { store.write('k', 1) }.not_to(change { Thread.list.size })
    end

    it 'returns true from bump_version' do
      expect(store.bump_version('name')).to be(true)
    end

    it 'returns the block value from fetch_versioned' do
      expect(store.fetch_versioned('name') { 42 }).to eq(42)
    end

    it 'expires the entries matching a glob' do
      store.write_multi('v/a' => 1, 'v/b' => 2)

      expect(store.expire_matched('v/*', race_condition_ttl: 120)).to eq(2)
    end
  end

  context 'with an unreachable Redis store and async_writes off' do
    let(:store) { unreachable_redis_store(async_writes: false, coalesce: false) }

    it 'returns nil from write' do
      expect(store.write('k', 1)).to be_nil
    end

    it 'returns nil from write_multi' do
      expect(store.write_multi('k' => 1)).to be_nil
    end
  end
end
