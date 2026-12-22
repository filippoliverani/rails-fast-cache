# frozen_string_literal: true

require 'securerandom'
require 'spec_helper'

describe RailsFastCache::Expire::Redis do
  let(:store) { build_store }

  before { store.clear }
  after { store.shutdown }

  def build_store(**) = RailsFastCache.store(:redis_cache_store, namespace: 'expire_redis', **)

  def names(count) = Array.new(count) { |index| "k#{index}" }

  def seed(names, value = 'old', **)
    store.write_multi(names.index_with(value), **)
    store.flush
  end

  def pttl(name) = store.redis.then { |client| client.pttl("expire_redis:#{name}") }

  def commands_processed = store.redis.then { |client| client.info('stats') }.fetch('total_commands_processed').to_i

  def commands
    before = commands_processed
    yield
    commands_processed - before - 1
  end

  def force(names, version:)
    now = Time.now.to_f
    argv = [now, [now].pack('E'), 240_000, described_class::SIGNATURE, version]
    names.each_slice(100).sum do |batch|
      keys = batch.map { |name| "expire_redis:#{name}" }
      store.redis.then { |client| client.eval(described_class::SCRIPT, keys:, argv:) }
    end
  end

  def read_elsewhere_during_fetch(name, **options)
    other = build_store
    seen = :not_yielded
    store.fetch(name, race_condition_ttl: 120, **options) { seen = other.read(name, **options) }
    seen
  ensure
    other.shutdown
  end

  shared_examples 'a path that marks entries expired' do
    context 'with 1,000 live entries' do
      before { seed(names(1000)) }

      it 'stays within its number of commands' do
        expect(commands { mark(names(1000)) }).to be <= limit
      end

      it 'counts every entry' do
        expect(mark(names(1000))).to eq(1000)
      end
    end

    context 'with 100 entries already marked' do
      before do
        seed(names(100))
        mark(names(100))
      end

      it 'spends no command on each entry' do
        expect(commands { mark(names(100)) }).to be <= 2
      end

      it 'counts none of them' do
        expect(mark(names(100))).to eq(0)
      end
    end

    context 'with one entry' do
      it 'makes the next read return nil' do
        seed(%w[a])
        mark(%w[a])

        expect(store.read('a')).to be_nil
      end

      it 'counts an entry named twice once' do
        seed(%w[a])

        expect(mark(%w[a a])).to eq(1)
      end

      it 'keeps the old value for another process while one fetch recomputes' do
        value = SecureRandom.hex(10_000)
        seed(%w[a], value)
        mark(%w[a])

        expect(read_elsewhere_during_fetch('a')).to eq(value)
      end

      it 'keeps the version of the entry' do
        seed(%w[a], version: 'v1')
        mark(%w[a])

        expect(read_elsewhere_during_fetch('a', version: 'v1')).to eq('old')
      end
    end

    context 'with the TTL of a key' do
      it 'caps a key without expiry' do
        seed(%w[a])
        mark(%w[a])

        expect(pttl('a')).to be_between(239_000, 240_000)
      end

      it 'shortens a longer one' do
        seed(%w[a], expires_in: 1000)
        mark(%w[a])

        expect(pttl('a')).to be_between(239_000, 240_000)
      end

      it 'keeps a shorter one' do
        seed(%w[a], expires_in: 60)
        mark(%w[a])

        expect(pttl('a')).to be_between(59_000, 60_000)
      end
    end

    context 'with a key that holds no entry' do
      it 'leaves a raw counter alone' do
        store.increment('counter')
        mark(%w[counter])

        expect(store.read('counter', raw: true)).to eq('1')
      end

      it 'does not count a raw counter' do
        store.increment('counter')

        expect(mark(%w[counter])).to eq(0)
      end

      it 'does not count a Redis list' do
        store.redis.then { |client| client.rpush('expire_redis:list', 'a') }

        expect(mark(%w[list])).to eq(0)
      end
    end
  end

  context "with the server's own version" do
    let(:limit) { 1030 }

    def mark(names) = store.expire_multi(names, race_condition_ttl: 120)

    it_behaves_like 'a path that marks entries expired'
  end

  context 'when forced to Redis 7.0' do
    let(:limit) { 2020 }

    def mark(names) = force(names, version: 0x070000)

    it_behaves_like 'a path that marks entries expired'
  end

  context 'when forced below Redis 7.0' do
    let(:limit) { 3020 }

    def mark(names) = force(names, version: 0)

    it_behaves_like 'a path that marks entries expired'
  end

  context 'when the server rejects MSETEX' do
    let(:user) { 'expire_redis_no_msetex' }
    let(:limited) { build_store(username: user, password: 'unused') }

    before do
      store.redis.then { |client| client.call('ACL', 'SETUSER', user, 'on', 'nopass', '~*', '&*', '+@all', '-msetex') }
    end

    after do
      limited.shutdown
      store.redis.then { |client| client.call('ACL', 'DELUSER', user) }
    end

    it 'still marks the entry expired' do
      seed(%w[a])
      limited.expire_multi(%w[a], race_condition_ttl: 120)

      expect(store.read('a')).to be_nil
    end
  end
end
