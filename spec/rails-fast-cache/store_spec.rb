# frozen_string_literal: true

require 'spec_helper'

describe RailsFastCache::Store do
  let(:store) { described_class.new(:memory_store) }
  let(:value) do
    {
      time: Time.now,
      string: SecureRandom.hex(2048)
    }
  end

  after { store.shutdown }

  [
    :memory_store,
    [:file_store, 'tmp/cache/'],
    :redis_cache_store
  ].each do |cache_store|
    context "with #{cache_store}" do
      let(:store) { described_class.new(*cache_store) }
      let(:values) { { 'store_spec_key_1' => value, 'store_spec_key_2' => value } }

      before { store.delete_matched('store_spec_*') }

      describe '#write' do
        it 'stores the value' do
          store.write('store_spec_key', value)
          store.shutdown

          expect(store.read('store_spec_key')).to eq(value)
        end
      end

      describe '#write_multi' do
        it 'stores the values' do
          store.write_multi(values)
          store.shutdown

          expect(store.read_multi('store_spec_key_1', 'store_spec_key_2')).to eq(values)
        end
      end
    end
  end

  describe '#options' do
    let(:store) { described_class.new(:memory_store, expires_in: 42) }

    it 'reflects options passed to the underlying cache store' do
      expect(store.options[:expires_in]).to eq(42)
    end
  end

  describe '#silence?' do
    it 'is true while the underlying cache store is muted' do
      expect(store.mute { store.silence? }).to be true
    end

    it 'is falsy once the mute block has returned' do
      store.mute { nil }

      expect(store).not_to be_silence
    end
  end

  describe '#namespace' do
    let(:store) { described_class.new(:memory_store, namespace: 'test_ns') }

    it 'reflects the namespace passed to the underlying cache store' do
      expect(store.namespace).to eq('test_ns')
    end
  end

  describe '#read_counter and #write_counter' do
    it 'delegates counter operations to the underlying cache store' do
      store.write_counter('store_spec_counter', 1)
      store.flush

      expect(store.read_counter('store_spec_counter')).to eq(1)
    end
  end

  describe '#flush' do
    it 'drains pending async writes' do
      store.write('flush_key', 'flush_value')
      store.flush

      expect(store.read('flush_key')).to eq('flush_value')
    end

    it 'leaves the pool running, so a later write still lands' do
      store.write('flush_key', 'flush_value')
      store.flush
      store.write('flush_key2', 'v2')
      store.flush

      expect(store.read('flush_key2')).to eq('v2')
    end
  end

  describe '#fetch' do
    it 'returns the block value synchronously even though the cache write is deferred' do
      expect(store.fetch('fetch_key') { 'computed' }).to eq('computed')
    end

    it 'reads nil or the value before the deferred write is flushed' do
      store.fetch('async_fetch_key') { 'fetched_value' }

      expect(store.read('async_fetch_key')).to be_nil.or eq('fetched_value')
    end

    it 'populates the cache asynchronously on a miss (value present after flush)' do
      store.fetch('async_fetch_key') { 'fetched_value' }
      store.flush

      expect(store.read('async_fetch_key')).to eq('fetched_value')
    end

    it 'does not re-execute the block on a cache hit' do
      store.fetch('hit_key') { 'original' }
      store.flush

      expect { |block| store.fetch('hit_key', &block) }.not_to yield_control
    end
  end

  describe '.supports_cache_versioning?' do
    it 'returns true' do
      expect(described_class.supports_cache_versioning?).to be(true)
    end
  end

  describe 'per-instance isolation' do
    let(:other_store) { described_class.new(:memory_store) }

    it 'each Store owns an independent scheduler (shutdown of one does not affect the other)' do
      other_store.write('iso_key', 'iso_value')
      other_store.shutdown
      store.write('iso_key2', 'iso_value2')
      store.flush

      expect(store.read('iso_key2')).to eq('iso_value2')
    end
  end
end
