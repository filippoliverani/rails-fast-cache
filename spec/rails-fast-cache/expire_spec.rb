# frozen_string_literal: true

require 'active_support/testing/time_helpers'
require 'spec_helper'

describe RailsFastCache::Expire do
  include ActiveSupport::Testing::TimeHelpers

  before { store.clear }

  after do
    travel_back
    store.shutdown
  end

  def read_during_fetch(key, **options)
    seen = :not_yielded
    store.fetch(key, **options) { seen = store.read(key, **options) }
    seen
  end

  def expire_twice(key)
    store.expire(key, race_condition_ttl: 10)
    travel 6.seconds
    store.expire(key, race_condition_ttl: 10)
    travel 5.seconds
  end

  context 'with a MemoryStore' do
    let(:store) { RailsFastCache.store(:memory_store) }

    before do
      store.write('k', 'old')
      store.flush
    end

    describe '#expire' do
      it 'makes the next read return nil' do
        store.expire('k', race_condition_ttl: 10)

        expect(store.read('k')).to be_nil
      end

      it 'keeps the old value for readers while one fetch recomputes' do
        store.expire('k', race_condition_ttl: 10)

        expect(read_during_fetch('k', race_condition_ttl: 10)).to eq('old')
      end

      it 'deletes the entry without race_condition_ttl' do
        store.expire('k')

        expect(read_during_fetch('k', race_condition_ttl: 10)).to be_nil
      end

      it 'returns false for a missing key' do
        expect(store.expire('missing', race_condition_ttl: 10)).to be(false)
      end

      it 'does not create a missing key' do
        store.expire('missing', race_condition_ttl: 10)

        expect(store.exist?('missing')).to be(false)
      end

      it 'leaves an expired entry alone' do
        expire_twice('k')

        expect(read_during_fetch('k', race_condition_ttl: 10)).to be_nil
      end
    end

    describe '#expire_multi' do
      it 'returns the number of entries expired' do
        store.write('other', 'old')

        expect(store.expire_multi(%w[k other missing], race_condition_ttl: 10)).to eq(2)
      end
    end

    describe '#expire_matched' do
      before do
        store.write_multi('views/a' => 'old', 'views/b' => 'old', 'other/c' => 'old', '.hidden' => 'old')
        store.flush
      end

      it 'returns the number of matching entries expired' do
        expect(store.expire_matched('views*', race_condition_ttl: 10)).to eq(2)
      end

      it 'matches keys that start with a dot' do
        store.expire_matched('*', race_condition_ttl: 10)

        expect(store.read('.hidden')).to be_nil
      end
    end
  end

  context 'with a FileStore' do
    let(:store) { RailsFastCache.store(:file_store, 'tmp/cache/expire') }

    before do
      store.write('k', 'old')
      store.flush
    end

    describe '#expire' do
      it 'makes the next read return nil' do
        store.expire('k', race_condition_ttl: 10)

        expect(store.read('k')).to be_nil
      end

      it 'keeps the old value for readers while one fetch recomputes' do
        store.expire('k', race_condition_ttl: 10)

        expect(read_during_fetch('k', race_condition_ttl: 10)).to eq('old')
      end

      it 'deletes the entry without race_condition_ttl' do
        store.expire('k')

        expect(read_during_fetch('k', race_condition_ttl: 10)).to be_nil
      end

      it 'returns false for a missing key' do
        expect(store.expire('missing', race_condition_ttl: 10)).to be(false)
      end

      it 'does not create a missing key' do
        store.expire('missing', race_condition_ttl: 10)

        expect(store.exist?('missing')).to be(false)
      end

      it 'leaves an expired entry alone' do
        expire_twice('k')

        expect(read_during_fetch('k', race_condition_ttl: 10)).to be_nil
      end
    end

    describe '#expire_multi' do
      it 'returns the number of entries expired' do
        store.write('other', 'old')

        expect(store.expire_multi(%w[k other missing], race_condition_ttl: 10)).to eq(2)
      end
    end

    describe '#expire_matched' do
      it 'is not supported' do
        expect { store.expire_matched('k*', race_condition_ttl: 10) }.to raise_error(NotImplementedError)
      end
    end
  end

  context 'with a NullStore' do
    let(:store) { RailsFastCache.store(:null_store) }

    it 'expire_matched_page returns no cursor and no count' do
      expect(store.expire_matched_page('*', { race_condition_ttl: 120 })).to eq([nil, 0])
    end

    it 'expire_matched returns 0' do
      expect(store.expire_matched('*', race_condition_ttl: 120)).to eq(0)
    end
  end

  context 'with a RedisCacheStore' do
    let(:store) { RailsFastCache.store(:redis_cache_store, namespace: 'expire') }

    before do
      store.write('k', 'old')
      store.flush
    end

    describe '#expire' do
      it 'makes the next read return nil' do
        store.expire('k', race_condition_ttl: 10)

        expect(store.read('k')).to be_nil
      end

      it 'keeps the old value for readers while one fetch recomputes' do
        store.expire('k', race_condition_ttl: 10)

        expect(read_during_fetch('k', race_condition_ttl: 10)).to eq('old')
      end

      it 'deletes the entry without race_condition_ttl' do
        store.expire('k')

        expect(read_during_fetch('k', race_condition_ttl: 10)).to be_nil
      end

      it 'deletes the entry with a race_condition_ttl under one second, as Rails readers do' do
        store.expire('k', race_condition_ttl: 0.5)

        expect(read_during_fetch('k', race_condition_ttl: 10)).to be_nil
      end

      it 'returns false for a missing key' do
        expect(store.expire('missing', race_condition_ttl: 10)).to be(false)
      end

      it 'does not create a missing key' do
        store.expire('missing', race_condition_ttl: 10)

        expect(store.exist?('missing')).to be(false)
      end

      it 'leaves an expired entry alone' do
        expire_twice('k')

        expect(read_during_fetch('k', race_condition_ttl: 10)).to be_nil
      end

      it 'returns false for an entry it cannot decode' do
        store.increment('counter')

        expect(store.expire('counter', race_condition_ttl: 10)).to be(false)
      end

      it 'leaves an entry it cannot decode' do
        store.increment('counter')
        store.expire('counter', race_condition_ttl: 10)

        expect(store.read('counter', raw: true)).to eq('1')
      end

      it 'returns false for an entry it cannot decode without race_condition_ttl' do
        store.increment('counter')

        expect(store.expire('counter')).to be(false)
      end

      it 'leaves an entry it cannot decode without race_condition_ttl' do
        store.increment('counter')
        store.expire('counter')

        expect(store.read('counter', raw: true)).to eq('1')
      end

      it 'waits for a queued write of the key' do
        store.write('queued', 'old')
        store.expire('queued', race_condition_ttl: 10)
        store.flush

        expect(store.read('queued')).to be_nil
      end
    end

    describe '#expire_multi' do
      it 'returns the number of entries expired' do
        store.write('other', 'old')

        expect(store.expire_multi(%w[k other missing], race_condition_ttl: 10)).to eq(2)
      end
    end

    describe '#expire of an entry written with options' do
      let(:other_process) { RailsFastCache.store(:redis_cache_store, namespace: 'expire') }

      before do
        store.write('versioned', 'old', version: 'v1')
        store.write('short', 'old', expires_in: 5)
        store.flush
      end

      after { other_process.shutdown }

      it 'keeps the version and the value' do
        store.expire('versioned', race_condition_ttl: 10)
        seen = store.fetch('versioned', version: 'v1', race_condition_ttl: 10) do
          other_process.read('versioned', version: 'v1', race_condition_ttl: 10)
        end

        expect(seen).to eq('old')
      end

      it 'expires an entry written with expires_in' do
        store.expire('short', race_condition_ttl: 10)

        expect(store.read('short')).to be_nil
      end

      it 'does not lengthen the time the backend keeps the entry' do
        store.expire('short', race_condition_ttl: 10)

        expect(store.redis.then { |client| client.pttl('expire:short') }).to be_between(1, 5000)
      end
    end

    describe '#expire with a request-local cache' do
      it 'drops the request-local copy' do
        reads = store.with_local_cache do
          [store.read('k'), store.expire('k', race_condition_ttl: 10) && store.read('k')]
        end

        expect(reads).to eq(['old', nil])
      end

      it 'drops the request-local copy when it deletes the entry' do
        reads = store.with_local_cache do
          [store.read('k'), store.expire('k') && store.read('k')]
        end

        expect(reads).to eq(['old', nil])
      end
    end

    describe '#expire_matched' do
      before do
        store.write_multi('views/a' => 'old', 'views/b' => 'old', 'other/c' => 'old')
        store.flush
      end

      it 'returns the number of matching entries expired' do
        expect(store.expire_matched('views*', race_condition_ttl: 10)).to eq(2)
      end

      it 'expires the matching entries' do
        store.expire_matched('views*', race_condition_ttl: 10)

        expect(store.read('views/a')).to be_nil
      end

      it 'leaves the other entries alone' do
        store.expire_matched('views*', race_condition_ttl: 10)

        expect(store.read('other/c')).to eq('old')
      end

      it 'expires only the keys the block accepts' do
        expect(store.expire_matched('views*', race_condition_ttl: 10) { |key| key.end_with?('a') }).to eq(1)
      end

      it 'yields the keys without the namespace' do
        keys = []
        store.expire_matched('views*', race_condition_ttl: 10) { |key| keys << key }

        expect(keys.sort).to eq(%w[views/a views/b])
      end

      it 'does not count an entry it cannot decode' do
        store.increment('views/counter')

        expect(store.expire_matched('views*', race_condition_ttl: 10)).to eq(2)
      end

      it 'leaves a counter under the glob' do
        store.increment('views/counter')
        store.expire_matched('views*', race_condition_ttl: 10)

        expect(store.read('views/counter', raw: true)).to eq('1')
      end

      it 'leaves a counter under the glob without race_condition_ttl' do
        store.increment('views/counter')
        store.expire_matched('views*')

        expect(store.read('views/counter', raw: true)).to eq('1')
      end

      it 'expires a key whose write is still queued' do
        land_slowly(store)
        store.write('views/new', 'v')

        expect(store.expire_matched('views/new', race_condition_ttl: 10)).to eq(1)
      end

      it 'rejects a matcher that is not a glob' do
        expect { store.expire_matched(/views/, race_condition_ttl: 10) }.to raise_error(ArgumentError)
      end
    end

    describe '#expire_matched_page' do
      before do
        store.write_multi(Array.new(3000) { |index| "pages/#{index}" }.index_with('old'))
        store.flush
      end

      def walk_pages
        counts = []
        cursor = nil
        loop do
          cursor, count = store.expire_matched_page('pages/*', { race_condition_ttl: 10 }, cursor:)
          counts << count
          break unless cursor
        end
        counts
      end

      it 'expires every matching entry across the pages' do
        expect(walk_pages.sum).to eq(3000)
      end

      it 'returns a cursor until the last page' do
        expect(walk_pages.size).to be > 1
      end
    end
  end

  context 'with a RedisCacheStore and a custom coder' do
    let(:store) { RailsFastCache.store(:redis_cache_store, namespace: 'expire', coder: Marshal) }

    before do
      store.write('k', 'old')
      store.flush
    end

    describe '#expire' do
      it 'makes the next read return nil' do
        store.expire('k', race_condition_ttl: 10)

        expect(store.read('k')).to be_nil
      end

      it 'keeps the old value for readers while one fetch recomputes' do
        store.expire('k', race_condition_ttl: 10)

        expect(read_during_fetch('k', race_condition_ttl: 10)).to eq('old')
      end

      it 'deletes the entry without race_condition_ttl' do
        store.expire('k')

        expect(read_during_fetch('k', race_condition_ttl: 10)).to be_nil
      end

      it 'returns false for a missing key' do
        expect(store.expire('missing', race_condition_ttl: 10)).to be(false)
      end

      it 'does not create a missing key' do
        store.expire('missing', race_condition_ttl: 10)

        expect(store.exist?('missing')).to be(false)
      end

      it 'leaves an expired entry alone' do
        expire_twice('k')

        expect(read_during_fetch('k', race_condition_ttl: 10)).to be_nil
      end
    end

    describe '#expire_multi' do
      it 'returns the number of entries expired' do
        store.write('other', 'old')

        expect(store.expire_multi(%w[k other missing], race_condition_ttl: 10)).to eq(2)
      end
    end

    describe '#expire_multi without race_condition_ttl' do
      let(:commands) { [] }
      let(:store) { recording_redis_store(commands, namespace: 'expire', coder: Marshal) }

      it 'reads the keys in one call and deletes them in another' do
        store.write('other', 'old')
        store.flush
        commands.clear
        store.expire_multi(%w[k other missing])

        expect(commands).to eq(%w[mget unlink])
      end
    end

    describe '#expire_matched' do
      before do
        store.write_multi('views/a' => 'old', 'views/b' => 'old', 'other/c' => 'old')
        store.flush
      end

      it 'returns the number of matching entries deleted' do
        expect(store.expire_matched('views*')).to eq(2)
      end

      it 'returns the number of matching entries expired with race_condition_ttl' do
        expect(store.expire_matched('views*', race_condition_ttl: 10)).to eq(2)
      end
    end
  end

  context 'with a RedisCacheStore and a coder that reads an undecodable value as nil' do
    let(:coder) { ActiveSupport::Cache::SerializerWithFallback::Marshal71WithFallback }
    let(:store) { RailsFastCache.store(:redis_cache_store, namespace: 'expire', coder:) }

    before { store.increment('counter') }

    describe '#expire' do
      it 'leaves an entry it cannot decode' do
        store.expire('counter', race_condition_ttl: 10)

        expect(store.read('counter', raw: true)).to eq('1')
      end

      it 'leaves an entry it cannot decode without race_condition_ttl' do
        store.expire('counter')

        expect(store.read('counter', raw: true)).to eq('1')
      end
    end

    describe '#expire_multi' do
      before do
        store.write('k', 'old')
        store.flush
      end

      it 'does not count an entry it cannot decode among entries' do
        expect(store.expire_multi(%w[k counter])).to eq(1)
      end

      it 'leaves an entry it cannot decode among entries' do
        store.expire_multi(%w[k counter])

        expect(store.read('counter', raw: true)).to eq('1')
      end
    end
  end

  context 'with an unreachable RedisCacheStore' do
    let(:store) { unreachable_redis_store(namespace: 'expire') }

    it 'returns false from expire without race_condition_ttl' do
      expect(store.expire('k')).to be(false)
    end
  end

  context 'with an unreachable RedisCacheStore and a custom coder' do
    let(:store) { unreachable_redis_store(namespace: 'expire', coder: Marshal) }

    it 'returns 0 from expire_multi without race_condition_ttl' do
      expect(store.expire_multi(%w[a b])).to eq(0)
    end
  end

  context 'with a Redis::Distributed store' do
    let(:names) { Array.new(20) { |index| "node/#{index}" } }
    let(:store) do
      RailsFastCache.store(:redis_cache_store, namespace: 'expire',
                                               url: %w[redis://localhost:6379/0 redis://127.0.0.1:6379/1])
    end

    it 'deletes entries on every node without race_condition_ttl' do
      store.write_multi(names.index_with('old'))
      store.flush

      expect(store.expire_multi(names)).to eq(20)
    end

    it 'raises NotImplementedError from expire_matched' do
      expect { store.expire_matched('node/*') }.to raise_error(NotImplementedError)
    end
  end

  context 'with a Redis::Distributed store with one node down' do
    let(:names) { Array.new(20) { |index| "node/#{index}" } }
    let(:store) do
      RailsFastCache.store(:redis_cache_store, namespace: 'expire', error_handler: ->(**) {},
                                               url: %w[redis://localhost:6379/0 redis://127.0.0.1:1])
    end

    before { names.each { |name| store.write(name, 'old', sync: true) } }

    it 'counts the entries it deletes on the reachable node' do
      expect(store.expire_multi(names)).to eq(6)
    end

    it 'deletes the entries on the reachable node' do
      store.expire_multi(names)

      expect(names.filter_map { |name| store.read(name) }).to be_empty
    end
  end

  context 'with a near cache' do
    let(:store) { build_near_store }
    let(:other_process) { build_near_store }

    before do
      store.write('k', 'old')
      store.flush
      other_process.read('k')
    end

    after { other_process.shutdown }

    def build_near_store = RailsFastCache.store(:redis_cache_store, namespace: 'expire', near_cache: { expires_in: 60 })

    describe '#expire' do
      it 'drops the value this process holds' do
        store.expire('k', race_condition_ttl: 10)

        expect(store.read('k')).to be_nil
      end

      it 'leaves the value another process holds until its near expires_in passes' do
        store.expire('k', race_condition_ttl: 10)

        expect(other_process.read('k')).to eq('old')
      end
    end
  end
end
