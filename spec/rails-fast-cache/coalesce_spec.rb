# frozen_string_literal: true

require 'spec_helper'
require 'timeout'

describe RailsFastCache::Coalesce do
  let(:store) { build_store }
  let(:runs) { Queue.new }
  let(:gate) { Queue.new }

  around { |example| Timeout.timeout(5) { example.run } }

  before { store.clear }

  after do
    gate.close
    store.shutdown
  end

  def build_store(**) = RailsFastCache.store(:redis_cache_store, namespace: 'coalesce', **)

  def start_threads(threads, stagger, &body)
    Array.new(threads) do |index|
      sleep(stagger) if index.positive?
      Thread.new(&body)
    end
  end

  def start_herd(key, threads = 5, stagger: 0, **options, &value)
    start_threads(threads, stagger) { fetch_counted(key, options, &value) }
  end

  def herd(...) = start_herd(...).map(&:value)

  def fetch_counted(key, options)
    store.fetch(key, **options) do
      runs << key
      sleep 0.05
      yield
    end
  rescue ArgumentError => e
    e.class
  end

  def multi_herd(threads = 5, stagger: 0, **options)
    start_threads(threads, stagger) { store.fetch_multi('a', 'b', **options) { |name| fetch_block(name) } }.map(&:value)
  end

  def fetch_block(name)
    runs << name
    sleep 0.05
    "#{name}!"
  end

  def ran = Array.new(runs.size) { runs.pop }

  def hold(key)
    Thread.new { store.fetch(key) { runs.push(key).then { gate.pop } } }
    sleep 0.01 until runs.size == 1
  end

  def in_fork
    reader, writer = IO.pipe
    Process.wait(fork { yield writer })
    writer.close
    reader.read
  end

  describe '#fetch' do
    it 'runs the block once for a herd that misses a cold key' do
      herd('k') { 1 }

      expect(runs.size).to eq(1)
    end

    it 'gives each thread its own copy of the value' do
      results = herd('k') { { 'a' => [1] } }

      expect([results.uniq, results.map(&:object_id).uniq.size]).to eq([[{ 'a' => [1] }], 5])
    end

    it 'raises the error of the block in every thread of the herd' do
      results = herd('k') { raise ArgumentError }

      expect([results, runs.size]).to eq([[ArgumentError] * 5, 1])
    end

    it 'serves the herd when the thread running the block is killed' do
      threads = start_herd('k', stagger: 0.01) { sleep(0.15).then { 'v' } }
      sleep 0.1
      threads.first.kill

      expect([threads.drop(1).map(&:value), runs.size]).to eq([['v'] * 4, 2])
    end

    it 'runs a nested fetch of the same key on the same thread' do
      expect(store.fetch('k') { store.fetch('k') { 'inner' } }).to eq('inner')
    end

    it 'runs the block in every thread with force: true' do
      herd('k', force: true) { 1 }

      expect(runs.size).to eq(5)
    end

    it 'does not serve a value of another version' do
      threads = [1, 2].map { |version| Thread.new { fetch_counted('k', { version: }) { version } } }

      expect(threads.map(&:value)).to eq([1, 2])
    end

    it 'starts a forked child with no flights', skip: !Process.respond_to?(:fork) do
      hold('k')

      expect(in_fork { |writer| writer.write(store.fetch('k') { 'child' }) }).to eq('child')
    end

    context 'with coalesce: false' do
      let(:store) { build_store(coalesce: false) }

      it 'runs the block in every thread of the herd' do
        herd('k') { 1 }

        expect(runs.size).to eq(5)
      end
    end
  end

  describe '#fetch_multi' do
    it 'runs the block once per key for a herd that misses cold keys' do
      multi_herd

      expect(runs.size).to eq(2)
    end

    it 'returns every key to every thread of the herd' do
      expect(multi_herd.uniq).to eq([{ 'a' => 'a!', 'b' => 'b!' }])
    end

    it 'runs the block once per key for threads that arrive while the first one computes' do
      multi_herd(stagger: 0.03)

      expect(runs.size).to eq(2)
    end

    it 'shares the flight of a fetch running on the same key' do
      fetcher = Thread.new { store.fetch('a') { fetch_block('a') } }.tap { sleep 0.01 }
      store.fetch_multi('a', 'b') { |name| fetch_block(name) }
      fetcher.join

      expect(ran.sort).to eq(%w[a b])
    end

    it 'runs the block in every thread with force: true' do
      multi_herd(force: true)

      expect(runs.size).to eq(10)
    end

    it 'does not write a nil value with skip_nil: true' do
      store.fetch_multi('a', skip_nil: true) { nil }
      store.flush

      expect(store.exist?('a')).to be(false)
    end
  end

  describe 'a flight that began before a change' do
    before { hold('k') }

    it 'is not joined by a fetch after #delete' do
      store.delete('k')

      expect(store.fetch('k') { 'fresh' }).to eq('fresh')
    end

    it 'is not joined by a fetch after #delete_multi' do
      store.delete_multi(['k'])

      expect(store.fetch('k') { 'fresh' }).to eq('fresh')
    end

    it 'is not joined by a fetch after #expire' do
      store.expire('k', race_condition_ttl: 10)

      expect(store.fetch('k') { 'fresh' }).to eq('fresh')
    end
  end
end
