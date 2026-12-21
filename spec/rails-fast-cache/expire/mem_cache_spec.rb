# frozen_string_literal: true

require 'spec_helper'

describe RailsFastCache::Expire::MemCache do
  after { store.shutdown }

  context 'with a reachable server' do
    let(:store) { RailsFastCache.store(:mem_cache_store, namespace: 'expire_mem_cache') }

    before do
      store.delete_multi(%w[k other counter])
      store.write('k', 'old')
      store.write('other', 'old')
      store.increment('counter')
      store.flush
    end

    describe '#expire_multi without race_condition_ttl' do
      it 'returns the number of entries deleted' do
        expect(store.expire_multi(%w[k other missing])).to eq(2)
      end

      it 'deletes the entries' do
        store.expire_multi(%w[k other])

        expect(store.read('k')).to be_nil
      end

      it 'does not count an entry it cannot decode' do
        expect(store.expire_multi(%w[k counter])).to eq(1)
      end

      it 'leaves an entry it cannot decode' do
        store.expire_multi(%w[k counter])

        expect(store.read('counter', raw: true)).to eq('1')
      end
    end

    describe '#expire_matched' do
      it 'raises NotImplementedError' do
        expect { store.expire_matched('k*') }.to raise_error(NotImplementedError)
      end
    end
  end

  context 'when no pooled connection is free' do
    let(:store) do
      RailsFastCache.store(:mem_cache_store, namespace: 'expire_mem_cache', pool: { size: 1, timeout: 0.05 })
    end
    let(:held) { Queue.new }
    let(:release) { Queue.new }
    let!(:holder) do
      Thread.new do
        store.instance_variable_get(:@data).with do
          held << true
          release.pop
        end
      end
    end

    before { held.pop }

    after do
      release << true
      holder.join
    end

    it 'returns 0 from expire_multi without race_condition_ttl' do
      expect(store.expire_multi(%w[a b])).to eq(0)
    end
  end
end
