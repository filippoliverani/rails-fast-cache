# frozen_string_literal: true

require 'spec_helper'

describe RailsFastCache::AsyncWrites do
  let(:logger) { instance_double(Logger, error: nil) }
  let(:store) { build_store }
  let(:inner) { store.instance_variable_get(:@cache_store) }

  after { store.shutdown }

  def build_store(cache_store_sym = :memory_store)
    RailsFastCache::Store.new(cache_store_sym)
  end

  describe '#write' do
    it 'returns true immediately without waiting for the write to complete' do
      expect(store.write('key', 'value')).to be(true)
    end

    it 'makes the value available after flush' do
      store.write('async_key', 'async_value')
      store.flush

      expect(store.read('async_key')).to eq('async_value')
    end

    it 'does not recurse into the async wrapper (inner write called exactly once)' do
      allow(inner).to receive(:write_entry).and_call_original
      store.write('recurse_key', 'value')
      store.flush

      expect(inner).to have_received(:write_entry).once
    end

    it 'logs an error on failure but does not raise' do
      inner.rails_fast_cache_logger = logger
      allow(inner).to receive(:write_entry).and_raise('boom')
      store.write('fail_key', 'value')
      store.flush

      expect(logger).to have_received(:error).with(a_string_including('boom'))
    end
  end

  describe '#write_multi' do
    it 'returns the hash immediately without waiting for the write to complete' do
      expect(store.write_multi('k1' => 'v1', 'k2' => 'v2')).to be_truthy
    end

    it 'makes all values available after flush' do
      store.write_multi('mk1' => 'mv1', 'mk2' => 'mv2')
      store.flush

      expect(store.read_multi('mk1', 'mk2')).to eq('mk1' => 'mv1', 'mk2' => 'mv2')
    end
  end
end
