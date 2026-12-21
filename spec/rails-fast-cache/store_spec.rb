# frozen_string_literal: true

require 'open3'
require 'spec_helper'

describe RailsFastCache, '.store' do
  let(:store) { described_class.store(:memory_store) }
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
      let(:store) { described_class.store(*cache_store) }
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
    let(:store) { described_class.store(:memory_store, expires_in: 42) }

    it 'reflects options passed to the underlying cache store' do
      expect(store.options[:expires_in]).to eq(42)
    end
  end

  describe 'the gem options' do
    let(:store) { described_class.store(:memory_store, near_cache: { expires_in: 1 }, expires_in_jitter: 0.1) }

    it 'do not reach the underlying cache store' do
      expect(store.options.keys & RailsFastCache::OPTIONS.keys).to eq([])
    end
  end

  describe 'serializer and compressor defaults' do
    let(:marshal) { ActiveSupport::Cache::SerializerWithFallback::Marshal71WithFallback }
    let(:redis_store) { described_class.store(:redis_cache_store, namespace: 'store_spec', **coder_options) }
    let(:coder_options) { {} }

    before { stub_const('StoreSpecValue', Struct.new(:a)) }

    after { redis_store.shutdown }

    def stock_reader(**options) = ActiveSupport::Cache::RedisCacheStore.new(namespace: 'store_spec', **options)

    it 'a memory store reads back a value MessagePack cannot serialize' do
      store.write('k', StoreSpecValue.new(1))

      expect(store.read('k')).to eq(StoreSpecValue.new(1))
    end

    it 'a memory store keeps its DupCoder' do
      expect(store.instance_variable_get(:@coder)).to be(ActiveSupport::Cache::MemoryStore::DupCoder)
    end

    it 'a null store returns the block value from fetch' do
      expect(described_class.store(:null_store).fetch('k') { StoreSpecValue.new(1) }).to eq(StoreSpecValue.new(1))
    end

    context 'with an explicit Marshal serializer and Zlib compressor' do
      let(:coder_options) { { serializer: marshal, compressor: Zlib } }

      it 'a Redis store writes Marshal and Zlib' do
        redis_store.write('k', StoreSpecValue.new('x' * 5000))
        redis_store.flush

        expect(stock_reader(**coder_options).read('k')).to eq(StoreSpecValue.new('x' * 5000))
      end
    end

    it 'a Redis store still defaults to MessagePack and Brotli' do
      redis_store.write('k', { 'a' => 'x' * 5000 })
      redis_store.flush
      reader = stock_reader(serializer: :message_pack, compressor: RailsFastCache::BrotliCompressor)

      expect(reader.read('k')).to eq({ 'a' => 'x' * 5000 })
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
    let(:store) { described_class.store(:memory_store, namespace: 'test_ns') }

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
    let(:store) { described_class.store(:file_store, 'tmp/cache/') }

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
    let(:store) { described_class.store(:file_store, 'tmp/cache/') }

    before { store.delete_matched(/fetch_key/) }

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

  it 'returns the underlying memory store' do
    expect(store).to be_an_instance_of(ActiveSupport::Cache::MemoryStore)
  end

  it 'returns the underlying file store' do
    expect(described_class.store(:file_store, 'tmp/cache/')).to be_an_instance_of(ActiveSupport::Cache::FileStore)
  end

  describe 'lane settings' do
    before { store.flush }

    it 'are read when the store is built' do
      stub_const('ENV', ENV.to_h.merge('RAILS_FAST_CACHE_THREADS' => '0'))

      expect { described_class.store(:memory_store) }.to raise_error(ArgumentError)
    end
  end

  describe 'at exit' do
    let(:store) { described_class.store(:file_store, 'tmp/cache/at_exit') }

    let(:slow_lanes) { 'store.rails_fast_cache_lanes = RailsFastCache::Lanes.from_env(handler: ->(_) { sleep 5 }); ' }

    before { store.clear }

    def run_child(script, env = {})
      setup = "require 'rails-fast-cache'; ActiveSupport::Cache::Store.logger = Logger.new($stdout); " \
              "store = RailsFastCache.store(:file_store, 'tmp/cache/at_exit'); "
      Open3.capture2e(env, RbConfig.ruby, '-Ilib', '-e', setup + script).first
    end

    it 'lands writes still queued when the process exits' do
      run_child("store.write('k', 'x' * 200_000)")

      expect(store.read('k')).to eq('x' * 200_000)
    end

    it 'logs writes still pending after RAILS_FAST_CACHE_EXIT_TIMEOUT' do
      output = run_child("#{slow_lanes}store.write('k', 1)", 'RAILS_FAST_CACHE_EXIT_TIMEOUT' => '0.2')

      expect(output).to include('dropped')
    end
  end

  describe 'loading the gem' do
    it 'does not load Active Job' do
      script = 'require "rails-fast-cache"; print defined?(ActiveJob).inspect'

      expect(Open3.capture2e(RbConfig.ruby, '-Ilib', '-e', script).first).to eq('nil')
    end
  end

  describe 'per-instance isolation' do
    let(:store) { described_class.store(:file_store, 'tmp/cache/') }
    let(:other_store) { described_class.store(:file_store, 'tmp/cache/') }

    it 'each store owns its lanes (shutdown of one does not affect the other)' do
      other_store.write('iso_key', 'iso_value')
      other_store.shutdown
      store.write('iso_key2', 'iso_value2')
      store.flush

      expect(store.read('iso_key2')).to eq('iso_value2')
    end
  end
end
