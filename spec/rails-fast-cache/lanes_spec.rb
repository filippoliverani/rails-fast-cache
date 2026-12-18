# frozen_string_literal: true

require 'spec_helper'

describe RailsFastCache::Lanes do
  let(:lanes) { described_class.new(handler:, count: 1, max_queue: 100) }
  let(:handler) { ->(batch) { batch.map(&:last).each(&:call).tap { batches << batch.size } } }
  let(:batches) { Queue.new }
  let(:gate) { Queue.new }
  let(:ran) { Queue.new }

  after do
    gate.close
    lanes.shutdown
  end

  def drain(queue) = Array.new(queue.size) { queue.pop }

  def finished?(thread) = !thread.join(1).nil?

  def post_three_from_a_thread(lanes) = Thread.new { 3.times { |index| lanes.post('a', -> { ran << index }) } }

  def in_fork
    reader, writer = IO.pipe
    Process.wait(fork { yield writer })
    writer.close
    reader.read
  end

  def rebuild_slowly_after_fake_fork
    lanes
    allow(Process).to receive(:pid).and_return(Process.pid + 1)
    slow_down_lane_building
    Thread.new { lanes.flush }.tap { sleep 0.01 }
  end

  def slow_down_lane_building
    allow(described_class::Lane).to(receive(:new).and_wrap_original { |new, *args| sleep(0.05) && new.call(*args) })
  end

  describe '#post' do
    context 'with three lanes' do
      let(:lanes) { described_class.new(handler:, count: 3, max_queue: 100) }

      it 'runs blocks for one key in call order' do
        200.times { |index| lanes.post('a', -> { ran << index }) }
        lanes.flush

        expect(drain(ran)).to eq((0...200).to_a)
      end
    end

    context 'with a full lane' do
      let(:lanes) { described_class.new(handler:, count: 1, max_queue: 2) }

      before { lanes.post('a', -> { gate.pop }) }

      it 'blocks the caller' do
        expect(post_three_from_a_thread(lanes).join(0.1)).to be_nil
      end

      it 'keeps call order once the lane makes room' do
        poster = post_three_from_a_thread(lanes)
        gate << :go
        lanes.flush(1) if finished?(poster)

        expect(drain(ran)).to eq([0, 1, 2])
      end
    end

    it 'runs the block on the calling thread after shutdown' do
      lanes.shutdown
      lanes.post('a', -> { ran << Thread.current })

      expect(ran.pop).to eq(Thread.current)
    end

    it 'hands the handler what queued up behind a running batch as one batch' do
      lanes.post('a', -> { gate.pop(timeout: 1) if ran << :started })
      3.times { lanes.post('a', -> {}) } if ran.pop
      gate.close
      lanes.flush(1)

      expect(drain(batches)).to eq([1, 3])
    end

    it 'keeps handling batches after the handler raises' do
      allow($stderr).to receive(:write)
      lanes.post('a', -> { raise 'boom' })
      lanes.post('a', -> { ran << :second }) if lanes.flush(1)
      lanes.flush(1)

      expect(drain(ran)).to eq([:second])
    end

    it 'warns about a block that raises' do
      lanes.post('a', -> { gate.pop || raise('boom') })

      expect do
        gate.close
        lanes.flush(1)
      end.to output(/lane job failed: RuntimeError: boom/).to_stderr
    end

    context 'when the parent holds a lane', skip: !Process.respond_to?(:fork) do
      before { lanes.post('a', -> { gate.pop }) }

      it 'runs blocks posted in a forked child' do
        output = in_fork do |writer|
          lanes.post('b', -> { writer.write('ran ') })
          writer.write(lanes.flush(2))
        end

        expect(output).to eq('ran true')
      end
    end

    it 'counts a block posted while another thread rebuilds the lanes after a fork' do
      rebuilder = rebuild_slowly_after_fake_fork
      lanes.post('a', -> { gate.pop })
      rebuilder.join

      expect(lanes.flush(0.05)).to be(false)
    end
  end

  describe '#wait' do
    it 'does not return while a block for the key is pending' do
      lanes.post('a', -> { gate.pop })
      waiter = Thread.new { lanes.wait('a') }

      expect(waiter.join(0.1)).to be_nil
    end

    it 'returns once the pending block for the key finished' do
      lanes.post('a', -> { gate.pop })
      waiter = Thread.new { lanes.wait('a') }
      gate << :go

      expect(finished?(waiter)).to be(true)
    end

    it 'returns at once for a key with nothing pending on a held lane' do
      lanes.post('a', -> { gate.pop })

      expect(finished?(Thread.new { lanes.wait('b') })).to be(true)
    end
  end

  describe '#flush' do
    it 'returns false when a block outlasts the timeout' do
      lanes.post('a', -> { gate.pop })

      expect(lanes.flush(0.05)).to be(false)
    end

    it 'returns true once the pending blocks finished' do
      lanes.post('a', -> { gate.pop })
      gate << :go

      expect(lanes.flush(1)).to be(true)
    end

    it 'returns true on an instance that never ran a block' do
      expect(lanes.flush(1)).to be(true)
    end
  end

  describe '.from_env' do
    def from_env(env) = described_class.from_env(env, handler:)

    it 'builds lanes from the defaults' do
      expect(from_env({}).flush(1)).to be(true)
    end

    it 'rejects a lane count that is not an integer' do
      expect { from_env({ 'RAILS_FAST_CACHE_THREADS' => 'x' }) }.to raise_error(ArgumentError)
    end

    it 'rejects a lane count of zero' do
      expect { from_env({ 'RAILS_FAST_CACHE_THREADS' => '0' }) }.to raise_error(ArgumentError)
    end

    it 'rejects a negative exit timeout' do
      expect { from_env({ 'RAILS_FAST_CACHE_EXIT_TIMEOUT' => '-1' }) }.to raise_error(ArgumentError)
    end

    it 'rejects a queue size of zero' do
      expect { from_env({ 'RAILS_FAST_CACHE_MAX_QUEUE' => '0' }) }.to raise_error(ArgumentError)
    end
  end
end
