# frozen_string_literal: true

require 'spec_helper'

describe RailsFastCache::AsyncWrites do
  let(:store) { build_store(:file_store, 'tmp/cache/async_writes', namespace: 'async_writes') }
  let(:big) { 'x' * 200_000 }

  after { store.shutdown }

  def build_store(*args, **options) = RailsFastCache.store(*args, **options)

  def build_redis_store = build_store(:redis_cache_store, namespace: 'async_writes')

  def after_queued_write(key = 'k')
    store.write(key, big)
    yield key
    store.flush
    store.read(key)
  end

  def hold_lane(store, gate, taken)
    land = lambda do |writes|
      taken << writes.size
      gate.pop
      store.rails_fast_cache_land(writes)
    end
    store.rails_fast_cache_lanes = RailsFastCache::Lanes.new(count: 1, max_queue: 10, handler: land)
  end

  def batched(store, gate = Queue.new, taken = Queue.new)
    hold_lane(store, gate, taken)
    store.write('held', 0) && taken.pop
    yield
    gate.close
    store.flush
  end

  context 'with an empty cache' do
    before { store.clear }

    describe '#write' do
      it 'returns true' do
        expect(store.write('k', 'v')).to be(true)
      end

      it 'makes the value readable after flush' do
        store.write('k', 'v')
        store.flush

        expect(store.read('k')).to eq('v')
      end

      it 'keeps the last of two writes to one key' do
        reads = Array.new(20) { |index| after_queued_write { |key| store.write(key, "v#{index}") } }

        expect(reads).to eq(Array.new(20) { |index| "v#{index}" })
      end

      it 'caches the value as it was when write was called' do
        array = [1]
        store.write('k', array)
        array << 2
        store.flush

        expect(store.read('k')).to eq([1])
      end

      it 'keeps expires_in and version' do
        store.write('k', 1, expires_in: 60, version: 2)
        store.flush

        expect([store.read('k', version: 2), store.read('k', version: 3)]).to eq([1, nil])
      end

      it 'expires the value after expires_in' do
        store.write('k', 1, expires_in: 0.2)
        store.flush
        sleep 0.4

        expect(store.read('k')).to be_nil
      end

      it 'fires cache_write.active_support on the calling thread' do
        threads = []
        ActiveSupport::Notifications.subscribed(->(*) { threads << Thread.current }, 'cache_write.active_support') do
          store.write('k', 'v')
        end

        expect(threads).to eq([Thread.current])
      end
    end

    describe '#write with a compressor' do
      let(:store) { build_store(:file_store, 'tmp/cache/async_writes', namespace: 'async_writes', compressor:) }
      let(:compressor) do
        Class.new do
          attr_reader :deflate_threads, :inflations

          def initialize
            @deflate_threads = []
            @inflations = 0
          end

          def deflate(string)
            deflate_threads << Thread.current
            Zlib.deflate(string)
          end

          def inflate(string)
            @inflations += 1
            Zlib.inflate(string)
          end
        end.new
      end

      it 'compresses off the calling thread' do
        store.write('k', big)
        store.flush

        expect(compressor.deflate_threads.map { |thread| thread == Thread.current }).to eq([false])
      end

      it 'stores compressed payloads for values written while the lane is busy' do
        batched(store) { store.write('a', big) && store.write('b', big) }

        expect([store.read('a'), store.read('b'), compressor.inflations]).to eq([big, big, 2])
      end

      it 'stores a compressed payload' do
        store.write('k', big)
        store.flush

        expect([store.read('k'), compressor.inflations]).to eq([big, 1])
      end
    end

    describe '#write of several values while the lane is busy' do
      let(:store) { build_redis_store }

      it 'stores every value' do
        batched(store) { store.write_multi('a' => 1, 'b' => 2, 'c' => big) }

        expect(store.read_multi('a', 'b', 'c')).to eq('a' => 1, 'b' => 2, 'c' => big)
      end

      it 'keeps the last of three writes to one key' do
        batched(store) { %w[v1 v2 v3].each { |value| store.write('k', value) } }

        expect(store.read('k')).to eq('v3')
      end

      it 'keeps the last write to a key across different options' do
        batched(store) { [60, nil, 60, nil].each_with_index { |ttl, index| store.write('k', index, expires_in: ttl) } }

        expect(store.read('k')).to eq(3)
      end

      it 'keeps expires_in per write' do
        batched(store) { { 'a' => 0.2, 'b' => 0.2, 'c' => 60 }.each { |k, ttl| store.write(k, 1, expires_in: ttl) } }
        sleep 0.4

        expect(store.read_multi('a', 'b', 'c')).to eq('c' => 1)
      end
    end

    describe '#write with unless_exist' do
      before { store.write('k', 1) }

      it 'returns false for a key with a queued write' do
        expect(store.write('k', 2, unless_exist: true)).to be(false)
      end

      it 'keeps the queued value' do
        store.write('k', 2, unless_exist: true)

        expect(store.read('k')).to eq(1)
      end

      it 'returns true for a missing key' do
        expect(store.write('missing', 2, unless_exist: true)).to be(true)
      end
    end

    describe '#write_multi' do
      it 'returns the hash it was given' do
        expect(store.write_multi('a' => 1, 'b' => 2)).to eq('a' => 1, 'b' => 2)
      end

      it 'makes all values readable after flush' do
        store.write_multi('a' => 1, 'b' => 2)
        store.flush

        expect(store.read_multi('a', 'b')).to eq('a' => 1, 'b' => 2)
      end
    end

    describe '#write_multi with more keys than the lanes hold' do
      before do
        land = store.method(:rails_fast_cache_land)
        store.rails_fast_cache_lanes = RailsFastCache::Lanes.new(count: 1, max_queue: 2, handler: land)
      end

      it 'writes every value before returning' do
        store.write_multi('a' => 1, 'b' => 2, 'c' => 3)

        expect(store.read_multi('a', 'b', 'c')).to eq('a' => 1, 'b' => 2, 'c' => 3)
      end

      it 'keeps its value over a write queued before it' do
        reads = Array.new(20) { after_queued_write { |key| store.write_multi(key => 'batch', 'b' => 2, 'c' => 3) } }

        expect(reads).to all(eq('batch'))
      end
    end

    describe '#delete' do
      it 'removes a value whose write was still queued' do
        reads = Array.new(20) { after_queued_write { |key| store.delete(key) } }

        expect(reads).to all(be_nil)
      end

      it 'returns true for a key written just before' do
        store.write('k', 'v')

        expect(store.delete('k')).to be(true)
      end

      it 'returns false for a missing key' do
        expect(store.delete('missing')).to be(false)
      end
    end

    describe '#delete_multi' do
      it 'counts the keys whose writes were still queued' do
        store.write_multi('a' => 1, 'b' => 2)

        expect(store.delete_multi(%w[a b])).to eq(2)
      end
    end

    describe '#clear' do
      it 'removes a value whose write was still queued' do
        store.write('k', 1)
        store.clear
        store.flush

        expect(store.read('k')).to be_nil
      end
    end

    describe 'counters' do
      let(:store) { build_redis_store }

      it 'increments a counter written just before' do
        store.write_counter('counter', 5)

        expect(store.increment('counter')).to eq(6)
      end

      it 'decrements with options on a Redis store' do
        store.write_counter('counter', 5)

        expect(store.decrement('counter', 2, expires_in: 60)).to eq(3)
      end

      it 'decrements with options on a memory store' do
        store = build_store(:memory_store)
        store.write_counter('counter', 5)

        expect(store.decrement('counter', 2, expires_in: 60)).to eq(3)
      end
    end

    describe 'inside a request-local cache' do
      let(:store) { build_redis_store }

      it 'runs a fetch block once for three fetches of a missing key' do
        calls = 0
        store.with_local_cache { 3.times { store.fetch('k') { calls += 1 } } }

        expect(calls).to eq(1)
      end

      it 'reads its own write' do
        store.write('k', 'old')
        store.flush
        read = store.with_local_cache { store.read('k') && store.write('k', 'new') && store.read('k') }

        expect(read).to eq('new')
      end

      it 'reads nil after a delete' do
        read = store.with_local_cache { store.write('k', 'v') && store.delete('k') && store.read('k') }

        expect(read).to be_nil
      end
    end

    describe 'on a store without write_serialized_entry' do
      let(:store) { build_store(:memory_store) }

      it 'writes synchronously' do
        store.write('k', 1)

        expect(store.read('k')).to eq(1)
      end

      it 'returns false for unless_exist on an existing key' do
        store.write('k', 1)

        expect(store.write('k', 2, unless_exist: true)).to be(false)
      end
    end
  end

  describe '#write with sync: true' do
    def stock_reader
      ActiveSupport::Cache::RedisCacheStore.new(
        namespace: 'async_writes', serializer: :message_pack, compressor: RailsFastCache::BrotliCompressor
      )
    end

    def land_slowly
      land = lambda do |writes|
        sleep 0.2
        store.rails_fast_cache_land(writes)
      end
      store.rails_fast_cache_lanes = RailsFastCache::Lanes.new(count: 1, max_queue: 10, handler: land)
    end

    def unreachable_redis_store(**)
      RailsFastCache.store(:redis_cache_store, url: 'redis://127.0.0.1:1', error_handler: ->(**) {}, **)
    end

    context 'with an unreachable backend' do
      let(:store) { unreachable_redis_store }

      it 'returns false when the backend is unreachable' do
        expect(store.write('k', 1, sync: true)).to be(false)
      end

      it 'still returns true for a queued write to an unreachable backend' do
        expect(store.write('k', 1)).to be(true)
      end
    end

    context 'with a near cache in front of an unreachable backend' do
      let(:store) { unreachable_redis_store(near_cache: { expires_in: 60 }) }

      it 'does not keep a failed write in the near cache' do
        store.write('k', 1, sync: true)

        expect(store.read('k')).to be_nil
      end
    end

    context 'with a circuit breaker in front of an unreachable backend' do
      let(:store) { unreachable_redis_store(circuit_breaker: { error_threshold: 1, error_timeout: 60 }) }

      it 'returns false on an open circuit' do
        store.write('k', 1, sync: true)

        expect(store.write('k', 1, sync: true)).to be(false)
      end
    end

    context 'with a reachable backend' do
      let(:store) { build_redis_store }

      before { store.clear }

      it 'returns true once the value is stored' do
        expect(store.write('k', 1, sync: true)).to be(true)
      end

      it 'is readable from another store before any flush' do
        land_slowly
        store.write('k', 1, sync: true)

        expect(stock_reader.read('k')).to eq(1)
      end

      it 'lands after a queued write of the same key' do
        land_slowly
        store.write('k', 'first')
        store.write('k', 'second', sync: true)
        store.flush

        expect(store.read('k')).to eq('second')
      end

      it 'stores the value of a fetch miss before fetch returns' do
        land_slowly
        store.fetch('k', sync: true) { 7 }

        expect(stock_reader.read('k')).to eq(7)
      end
    end
  end

  describe 'on a null store' do
    let(:store) { build_store(:null_store) }

    it 'starts no lane thread' do
      expect { store.write('k', 1) }.not_to(change { Thread.list.size })
    end

    it 'returns what NullStore#write returns' do
      expect(store.write('k', 1)).to be(true)
    end
  end

  describe 'a failed write' do
    let!(:store) { build_store(:file_store, '/dev/null/cache') }
    let(:log) { StringIO.new }

    around do |example|
      original = ActiveSupport::Cache::Store.logger
      example.run
    ensure
      ActiveSupport::Cache::Store.logger = original
    end

    before { ActiveSupport::Cache::Store.logger = Logger.new(log) }

    it 'does not raise' do
      expect(store.write('k', 'v')).to be(true)
    end

    it 'is logged once per backend call for values written while the lane was busy' do
      batched(store) { store.write('a', 1) && store.write('b', 2) }

      expect(log.string.scan('async write failed').size).to eq(2)
    end

    it 'is logged through a logger assigned after the store was built' do
      store.write('k', 'v')
      store.flush

      expect(log.string).to include('Errno::')
    end
  end
end
