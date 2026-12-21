# frozen_string_literal: true

require 'active_support/testing/time_helpers'
require 'spec_helper'

describe RailsFastCache::Versioned do
  include ActiveSupport::Testing::TimeHelpers

  let(:store) { build_store }
  let(:other_process) { build_store }
  let(:computed) { [] }

  before { %w[versioned versioned-a versioned-b].each { |namespace| store.clear(namespace:) } }

  after do
    travel_back
    store.shutdown
    other_process.shutdown
  end

  def build_store = RailsFastCache.store(:redis_cache_store, namespace: 'versioned')

  def fetch_config(cache = store, value = 'old')
    cache.fetch_versioned('config', revalidate_after: 5) do
      computed << value
      { 'nested' => { 'value' => value } }
    end
  end

  def read_keys_during(&)
    keys = []
    callback = ->(*, payload) { keys << payload[:key] }
    ActiveSupport::Notifications.subscribed(callback, 'cache_read.active_support', &)
    keys
  end

  describe '#fetch_versioned' do
    it 'runs the block once for two calls' do
      2.times { fetch_config }

      expect(computed).to eq(['old'])
    end

    it 'returns the same object to every call' do
      expect(fetch_config).to equal(fetch_config)
    end

    it 'returns a value frozen all the way down' do
      expect(fetch_config.dig('nested', 'value')).to be_frozen
    end

    it 'returns a nested hash that cannot be changed' do
      expect { fetch_config['nested']['added'] = 1 }.to raise_error(FrozenError)
    end

    it "leaves the block's own object unfrozen" do
      settings = { 'value' => +'old' }
      store.fetch_versioned('config') { settings }

      expect([settings.frozen?, settings['value'].frozen?]).to eq([false, false])
    end

    it 'keeps one value per namespace' do
      values = %w[versioned-a versioned-b].map { |namespace| store.fetch_versioned('config', namespace:) { namespace } }

      expect(values).to eq(%w[versioned-a versioned-b])
    end

    it 'shares the value with other processes through the backend' do
      fetch_config
      store.flush

      expect(other_process.fetch_versioned('config') { raise 'recomputed' }).to eq('nested' => { 'value' => 'old' })
    end

    it 'does not run the block again when the version is unchanged' do
      fetch_config
      travel 6.seconds
      fetch_config

      expect(computed).to eq(['old'])
    end

    it 'reads only the version pointer when it revalidates' do
      fetch_config
      travel 6.seconds

      expect(read_keys_during { fetch_config }).to eq(['versioned:config/version'])
    end

    it 'counts revalidate_after from the read of the version pointer' do
      store.fetch_versioned('config', revalidate_after: 5) { 'old'.tap { travel 4.seconds } }
      travel 2.seconds

      expect(read_keys_during { fetch_config }).to eq(['versioned:config/version'])
    end
  end

  describe '#fetch_versioned on a store that keeps no version pointer' do
    let(:store) { RailsFastCache.store(:null_store) }

    it 'runs the block once across revalidations' do
      2.times { fetch_config.then { travel 6.seconds } }

      expect(computed).to eq(['old'])
    end

    it 'runs the block again after bump_version' do
      fetch_config
      store.bump_version('config')
      fetch_config(store, 'new')

      expect(computed).to eq(%w[old new])
    end
  end

  describe '#fetch_versioned once the version pointer is gone' do
    it 'loads a new value at the next revalidation' do
      fetch_config
      store.clear(namespace: 'versioned')
      travel 6.seconds
      fetch_config(store, 'new')

      expect(computed).to eq(%w[old new])
    end
  end

  describe '#bump_version' do
    before do
      fetch_config
      store.flush
      other_process.bump_version('config')
    end

    it 'keeps the old value until the next revalidation' do
      expect(fetch_config(store, 'new').dig('nested', 'value')).to eq('old')
    end

    it 'makes every process load a new value at its next revalidation' do
      travel 6.seconds

      expect(fetch_config(store, 'new').dig('nested', 'value')).to eq('new')
    end
  end

  describe '#bump_version result' do
    context 'with an unreachable backend' do
      def unreachable_redis_store(**)
        RailsFastCache.store(:redis_cache_store, url: 'redis://127.0.0.1:1', error_handler: ->(**) {}, **)
      end

      let(:store) { unreachable_redis_store(namespace: 'versioned') }

      it 'returns false when the bump does not reach the backend' do
        expect(store.bump_version('config')).to be(false)
      end
    end

    context 'with a memory store' do
      let(:store) { RailsFastCache.store(:memory_store) }

      it 'returns true with no published version' do
        expect(store.bump_version('config')).to be(true)
      end

      it 'returns true with a published version' do
        fetch_config

        expect(store.bump_version('config')).to be(true)
      end
    end
  end

  describe '#bump_version with a namespace' do
    def fetch_in(namespace, value) = store.fetch_versioned('config', namespace:, revalidate_after: 0) { value }

    it 'makes only that namespace load a new value' do
      fetch_in('versioned-a', 'old')
      fetch_in('versioned-b', 'old')
      store.bump_version('config', namespace: 'versioned-a')

      expect([fetch_in('versioned-a', 'new'), fetch_in('versioned-b', 'new')]).to eq(%w[new old])
    end
  end
end
