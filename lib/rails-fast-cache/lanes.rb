# frozen_string_literal: true

module RailsFastCache
  class Lanes
    Lane = Struct.new(:mutex, :changed, :jobs, :pending, :thread)

    attr_reader :exit_timeout

    def self.from_env(env = ENV, handler:)
      new(
        handler:,
        count: Integer(env.fetch('RAILS_FAST_CACHE_THREADS', 3)),
        max_queue: Integer(env.fetch('RAILS_FAST_CACHE_MAX_QUEUE', 100)),
        exit_timeout: Float(env.fetch('RAILS_FAST_CACHE_EXIT_TIMEOUT', 10))
      )
    end

    def initialize(count:, max_queue:, handler:, exit_timeout: 10)
      raise ArgumentError, "count and max_queue must be positive, got #{count} and #{max_queue}" unless
        count.positive? && max_queue.positive?
      raise ArgumentError, "exit_timeout must not be negative, got #{exit_timeout}" if exit_timeout.negative?

      @handler = handler
      @count = count
      @max_queue = max_queue
      @exit_timeout = exit_timeout
      @closed = false
      @reset_mutex = Mutex.new
      reset
    end

    def post(key, item)
      lane = lane_for(key)
      queued = lane.mutex.synchronize { enqueue(lane, key, item) unless @closed }
      @handler.call([[key, item]]) unless queued
      nil
    end

    def wait(key)
      lane = lane_for(key)
      lane.mutex.synchronize { lane.changed.wait(lane.mutex) while lane.pending.key?(key) }
      nil
    end

    def capacity = @count * @max_queue

    def flush(timeout = nil)
      deadline = timeout && (now + timeout)
      lanes.all? { |lane| drain(lane, deadline) }
    end

    def shutdown
      flush
      lanes.each do |lane|
        lane.mutex.synchronize do
          @closed = true
          lane.changed.broadcast
        end
        lane.thread&.join
      end
    end

    private

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    def lane_for(key) = lanes[key.hash % @count]

    def lanes
      @reset_mutex.synchronize { reset unless @pid == Process.pid } unless @pid == Process.pid
      @lanes
    end

    def reset
      @lanes = Array.new(@count) { Lane.new(Mutex.new, ConditionVariable.new, [], Hash.new(0), nil) }
      @pid = Process.pid
    end

    def enqueue(lane, key, item)
      start(lane)
      lane.changed.wait(lane.mutex) while lane.jobs.size >= @max_queue
      lane.jobs << [key, item]
      lane.pending[key] += 1
      start(lane)
      lane.changed.broadcast
    end

    def start(lane) = lane.thread&.alive? || (lane.thread = Thread.new { work(lane) })

    def drain(lane, deadline)
      lane.mutex.synchronize do
        until lane.pending.empty?
          remaining = deadline && (deadline - now)
          break if remaining && remaining <= 0

          lane.changed.wait(lane.mutex, remaining)
        end
        lane.pending.empty?
      end
    end

    def work(lane)
      until (batch = next_batch(lane)).empty?
        begin
          @handler.call(batch)
        rescue StandardError => e
          $stderr.write("[rails-fast-cache] lane job failed: #{e.class}: #{e.message}\n")
        ensure
          finish(lane, batch)
        end
      end
    end

    def next_batch(lane)
      lane.mutex.synchronize do
        lane.changed.wait(lane.mutex) while lane.jobs.empty? && !@closed
        lane.thread = nil if lane.jobs.empty?
        lane.jobs.dup
      end
    end

    def finish(lane, batch)
      lane.mutex.synchronize do
        lane.jobs.shift(batch.size)
        batch.map(&:first).each { |key| lane.pending.delete(key) if (lane.pending[key] -= 1).zero? }
        lane.changed.broadcast
      end
    end
  end
end
