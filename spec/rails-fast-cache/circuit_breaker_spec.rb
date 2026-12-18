# frozen_string_literal: true

require 'socket'
require 'spec_helper'
require 'active_support/testing/time_helpers'

class BreakerGate
  def initialize
    @server = TCPServer.new('127.0.0.1', 0)
    @sockets = []
    @up = true
    @lock = Mutex.new
    Thread.new { accept }
  end

  def url = "redis://127.0.0.1:#{@server.addr[1]}/0"

  def up = @lock.synchronize { @up = true }

  def down
    @lock.synchronize do
      @up = false
      @sockets.each(&:close)
      @sockets.clear
    end
  end

  def close = @server.close.then { down }

  private

  def accept
    loop { serve(@server.accept) }
  rescue IOError
    nil
  end

  def serve(client)
    @lock.synchronize do
      next client.close unless @up

      redis = TCPSocket.new('127.0.0.1', 6379)
      @sockets.push(client, redis)
      forward(client, redis)
      forward(redis, client)
    end
  end

  def forward(from, into)
    Thread.new do
      loop { into.write(from.readpartial(65_536)) }
    rescue IOError, SystemCallError
      nil
    end
  end
end

describe RailsFastCache::CircuitBreaker do
  include ActiveSupport::Testing::TimeHelpers

  let(:gate) { BreakerGate.new }
  let(:handled) { [] }
  let(:store) { build_store(circuit_breaker: { error_threshold: 2, error_timeout: 5 }) }

  before do
    store.write('k', 'v')
    store.flush
  end

  after do
    travel_back
    store.shutdown
    gate.close
  end

  def build_store(**)
    error_handler = ->(method:, **) { handled << method }
    RailsFastCache.store(:redis_cache_store, url: gate.url, namespace: 'breaker', error_handler:, **)
  end

  def read_with_gate(state, reads = 1)
    gate.public_send(state)
    Array.new(reads) { store.read('k') }
  end

  def write_and_flush(name)
    store.write(name, 'v')
    store.flush
  end

  it 'skips reads once error_threshold of them failed in a row' do
    read_with_gate(:down, 5)

    expect(handled).to eq(%i[read_entry read_entry])
  end

  context 'without circuit_breaker:' do
    let(:store) { build_store }

    it 'tries every read' do
      read_with_gate(:down, 5)

      expect(handled.size).to eq(5)
    end
  end

  it 'counts failed queued writes and skips the next read' do
    gate.down
    write_and_flush('w0')
    write_and_flush('w1')
    store.read('k')

    expect(handled).to eq(%i[write_entry write_entry])
  end

  it 'lets one read through once error_timeout has passed' do
    read_with_gate(:down, 2)
    travel(6.seconds)
    read_with_gate(:down, 5)

    expect(handled.size).to eq(3)
  end

  it 'admits one probe and skips the operations that arrive while it runs' do
    breaker = described_class.new(error_threshold: 1, error_timeout: 5)
    breaker.failure
    travel(6.seconds)

    expect([breaker.admit?, breaker.admit?]).to eq([true, false])
  end

  it 'closes when the read let through succeeds' do
    read_with_gate(:down, 2)
    gate.up

    expect([store.read('k'), travel(6.seconds) { store.read('k') }]).to eq([nil, 'v'])
  end

  it 'sets the count of failures back to zero on a success' do
    read_with_gate(:down)
    read_with_gate(:up)
    read_with_gate(:down, 2)

    expect(handled.size).to eq(3)
  end

  it 'rejects a store without failsafe' do
    expect { RailsFastCache.store(:memory_store, circuit_breaker: {}) }.to raise_error(ArgumentError)
  end

  it 'rejects an error_threshold that is not positive' do
    expect { build_store(circuit_breaker: { error_threshold: 0 }) }.to raise_error(ArgumentError)
  end
end
