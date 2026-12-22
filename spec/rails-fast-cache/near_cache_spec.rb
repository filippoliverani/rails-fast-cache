# frozen_string_literal: true

require 'spec_helper'

describe RailsFastCache::NearCache do
  let(:store) { build_store(near_cache: { expires_in: 60 }) }
  let(:other_process) { build_store }
  let(:big) { 'x' * 200_000 }

  before { other_process.clear }

  after do
    store.shutdown
    other_process.shutdown
  end

  def build_store(**options) = RailsFastCache.store(:redis_cache_store, namespace: 'near_cache', **options)

  def write_elsewhere(key, value, **options)
    other_process.write(key, value, **options)
    other_process.flush
  end

  describe '.store' do
    it 'rejects a near cache without expires_in' do
      expect { build_store(near_cache: { expires_in: nil }) }.to raise_error(ArgumentError)
    end
  end

  describe '#read' do
    it 'returns a value this process wrote before it reaches the backend' do
      store.write('k', big)

      expect(store.read('k')).to eq(big)
    end

    it 'keeps a value another process deleted' do
      write_elsewhere('k', 'v')
      store.read('k')
      other_process.delete('k')

      expect(store.read('k')).to eq('v')
    end

    it 'does not share the cached object with the writer' do
      array = [1]
      store.write('k', array)
      array << 2

      expect(store.read('k')).to eq([1])
    end

    it 'does not share the cached object with a reader' do
      store.write('k', [1])
      store.read('k') << 2

      expect(store.read('k')).to eq([1])
    end

    it 'returns nil once the shorter expires_in of the entry has passed' do
      store.write('k', 'v', expires_in: 0.1)
      sleep 0.2

      expect(store.read('k')).to be_nil
    end

    it 'returns a value Marshal cannot dump from the backend' do
      store.write('k', Hash.new { |hash, key| hash[key] = [] }.merge(x: [1]))
      store.flush

      expect(store.read('k')).to eq(x: [1])
    end

    it 'returns a raw value this process wrote as the backend stores it' do
      store.write('counter', 1, raw: true)

      expect(store.read('counter', raw: true)).to eq('1')
    end
  end

  describe 'with a FileStore backend' do
    let(:store) { build_file_store(near_cache: { expires_in: 60 }) }
    let(:other_process) { build_file_store }
    let(:record) { Data.define(:cache_key, :cache_version) }

    def build_file_store(**options) = RailsFastCache.store(:file_store, 'tmp/cache/near_cache_versions', **options)

    it 'reads what another process wrote under a newer record version' do
      write_elsewhere(record.new('records/1', 1), 'v1')
      store.read(record.new('records/1', 1))
      write_elsewhere(record.new('records/1', 2), 'v2')

      expect(store.read(record.new('records/1', 2))).to eq('v2')
    end

    it 'fetches what another process wrote under a newer version' do
      write_elsewhere('k', 'v1', version: 1)
      store.read('k', version: 1)
      write_elsewhere('k', 'v2', version: 2)

      expect(store.fetch('k', version: 2) { 'recomputed' }).to eq('v2')
    end

    it 'reads many values another process wrote under a newer record version' do
      write_elsewhere(record.new('records/1', 1), 'v1')
      store.read_multi(record.new('records/1', 1))
      write_elsewhere(record.new('records/1', 2), 'v2')

      expect(store.read_multi(record.new('records/1', 2))).to eq(record.new('records/1', 2) => 'v2')
    end

    it 'keeps a write that lands while a read waits on the backend' do
      write_elsewhere('k', 'old')
      write_during_next_backend_read('k', 'new')
      store.read('k')

      expect(store.read('k')).to eq('new')
    end

    it 'returns a raw value this process wrote as the backend stores it' do
      store.write('counter', 1, raw: true)

      expect(store.read('counter', raw: true)).to eq(1)
    end

    def write_during_next_backend_read(key, value)
      written = false
      allow(File).to receive(:binread).and_wrap_original do |original, *args|
        original.call(*args).tap { written ||= store.write(key, value) }
      end
    end
  end

  describe '#read after expires_in' do
    let(:store) { build_store(near_cache: { expires_in: 0.1 }) }

    def expire_near_entries_during_lookup
      allow(store.rails_fast_cache_near).to receive(:fresh_entry).and_wrap_original do |original, key|
        original.call(key).tap { sleep 0.15 }
      end
    end

    it 'leaves the backend value alone when the near entry expires during the read' do
      store.write('k', 'v')
      store.flush
      expire_near_entries_during_lookup
      store.read('k')

      expect(other_process.read('k')).to eq('v')
    end

    it 'returns what another process wrote over a value this process read' do
      write_elsewhere('k', 'old')
      store.read('k')
      write_elsewhere('k', 'new')
      sleep 0.2

      expect(store.read('k')).to eq('new')
    end

    it 'returns what another process wrote over a value this process wrote' do
      store.write('k', 'old')
      store.flush
      write_elsewhere('k', 'new')
      sleep 0.2

      expect(store.read('k')).to eq('new')
    end
  end

  describe '#read_multi' do
    it 'returns values this process wrote before they reach the backend' do
      store.write_multi('a' => big, 'b' => big)

      expect(store.read_multi('a', 'b')).to eq('a' => big, 'b' => big)
    end

    it 'keeps a value another process deleted' do
      write_elsewhere('k', 'v')
      store.read_multi('k')
      other_process.delete('k')

      expect(store.read_multi('k')).to eq('k' => 'v')
    end

    it 'asks the backend for the keys this process does not hold' do
      store.write('a', 1)
      write_elsewhere('b', 2)

      expect(store.read_multi('a', 'b', 'missing')).to eq('a' => 1, 'b' => 2)
    end

    it 'does not share the cached object with a reader' do
      store.write('k', [1])
      store.read_multi('k')['k'] << 2

      expect(store.read_multi('k')).to eq('k' => [1])
    end

    it 'leaves out a value held under another version' do
      store.write('k', 'v', version: 1)

      expect(store.read_multi('k', version: 2)).to eq({})
    end
  end

  describe '#read_multi after expires_in' do
    let(:store) { build_store(near_cache: { expires_in: 0.1 }) }

    it 'returns what another process wrote over a value this process read' do
      write_elsewhere('k', 'old')
      store.read_multi('k')
      write_elsewhere('k', 'new')
      sleep 0.2

      expect(store.read_multi('k')).to eq('k' => 'new')
    end
  end

  describe '#fetch_multi' do
    it 'runs the block only for the keys neither this process nor the backend holds' do
      store.write('a', 1)
      write_elsewhere('b', 2)

      expect(store.fetch_multi('a', 'b', 'c') { |name| "new #{name}" }).to eq('a' => 1, 'b' => 2, 'c' => 'new c')
    end

    it 'keeps a value another process deleted' do
      write_elsewhere('k', 'v')
      store.fetch_multi('k') { 'new' }
      other_process.delete('k')

      expect(store.fetch_multi('k') { 'new' }).to eq('k' => 'v')
    end
  end

  describe '#write with unless_exist' do
    it 'keeps the stored value when the key exists' do
      write_elsewhere('k', 'old')
      store.write('k', 'new', unless_exist: true)

      expect(store.read('k')).to eq('old')
    end
  end

  describe '#write_multi' do
    it 'makes the values readable before they reach the backend' do
      store.write_multi('a' => big, 'b' => big)

      expect([store.read('a'), store.read('b')]).to eq([big, big])
    end

    context 'with an unreachable backend and more keys than the lanes hold' do
      let(:store) { unreachable_redis_store(near_cache: { expires_in: 60 }) }

      before do
        land = store.method(:rails_fast_cache_land)
        store.rails_fast_cache_lanes = RailsFastCache::Lanes.new(count: 1, max_queue: 1, handler: land)
      end

      it 'does not keep the values of a failed write' do
        store.write_multi('a' => 1, 'b' => 2)

        expect([store.read('a'), store.read('b')]).to eq([nil, nil])
      end
    end
  end

  describe '#delete' do
    it 'removes the value from this process' do
      store.write('k', 'v')
      store.delete('k')

      expect(store.read('k')).to be_nil
    end
  end

  describe '#delete_multi' do
    it 'removes the values from this process' do
      store.write_multi('a' => 1, 'b' => 2)
      store.delete_multi(%w[a b])

      expect([store.read('a'), store.read('b')]).to eq([nil, nil])
    end
  end

  describe '#increment' do
    it 'makes the next read return the new count' do
      store.write('counter', 1, raw: true)
      store.increment('counter')

      expect(store.read('counter', raw: true).to_i).to eq(2)
    end
  end

  describe '#decrement' do
    it 'makes the next read return the new count' do
      store.write('counter', 5, raw: true)
      store.decrement('counter')

      expect(store.read('counter', raw: true).to_i).to eq(4)
    end
  end

  describe '#clear' do
    let(:store) { RailsFastCache.store(:file_store, 'tmp/cache/near_cache', near_cache: { expires_in: 60 }) }

    it 'removes the values from this process' do
      store.write('k', 'v')
      store.clear

      expect(store.read('k')).to be_nil
    end
  end

  describe '#delete_matched' do
    it 'removes the values from this process' do
      store.write('k', 'v')
      store.delete_matched('*')

      expect(store.read('k')).to be_nil
    end
  end
end
