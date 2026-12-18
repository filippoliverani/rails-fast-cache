# frozen_string_literal: true

module RailsFastCache
  # Runs posted blocks in per-key call order on a fixed set of single-thread lanes.
  class Lanes
    Lane = Struct.new(:mutex, :changed, :jobs, :pending, :thread)

    attr_reader :exit_timeout

    def self.from_env(env = ENV)
      new(
        count: Integer(env.fetch('RAILS_FAST_CACHE_THREADS', 3)),
        max_queue: Integer(env.fetch('RAILS_FAST_CACHE_MAX_QUEUE', 100)),
        exit_timeout: Float(env.fetch('RAILS_FAST_CACHE_EXIT_TIMEOUT', 10))
      )
    end

    def initialize(count:, max_queue:, exit_timeout: 10)
      raise ArgumentError, "count and max_queue must be positive, got #{count} and #{max_queue}" unless
        count.positive? && max_queue.positive?
      raise ArgumentError, "exit_timeout must not be negative, got #{exit_timeout}" if exit_timeout.negative?

      @count = count
      @max_queue = max_queue
      @exit_timeout = exit_timeout
      @closed = false
      @reset_mutex = Mutex.new
      reset
    end

    # Queues the block behind every block posted earlier for the same key.
    # After shutdown the block runs on the calling thread.
    def post(key, &job)
      lane = lane_for(key)
      queued = lane.mutex.synchronize { enqueue(lane, key, job) unless @closed }
      yield unless queued
      nil
    end

    # Returns once no block for the key is queued or running.
    def wait(key)
      lane = lane_for(key)
      lane.mutex.synchronize { lane.changed.wait(lane.mutex) while lane.pending.key?(key) }
      nil
    end

    def capacity = @count * @max_queue

    # True when every lane went idle before the timeout.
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

    # A forked child owns neither the parent's threads nor its queued jobs.
    def lanes
      @reset_mutex.synchronize { reset unless @pid == Process.pid } unless @pid == Process.pid
      @lanes
    end

    # Assigns @pid last: a thread that sees the new pid skips the lock and must find the new lanes.
    def reset
      @lanes = Array.new(@count) { Lane.new(Mutex.new, ConditionVariable.new, [], Hash.new(0), nil) }
      @pid = Process.pid
    end

    # Called with lane.mutex held; returns a truthy value.
    def enqueue(lane, key, job)
      start(lane)
      lane.changed.wait(lane.mutex) while lane.jobs.size >= @max_queue
      lane.jobs << [key, job]
      lane.pending[key] += 1
      start(lane)
      lane.changed.broadcast
    end

    # Called with lane.mutex held; the worker clears lane.thread under it before exiting.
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
      while (key, job = next_job(lane)) && job
        begin
          job.call
        rescue StandardError => e
          # One failure must not stop the lane. AsyncWrites logs its own; this reports the rest,
          # through $stderr rather than warn, which -W0 silences.
          $stderr.write("[rails-fast-cache] lane job failed: #{e.class}: #{e.message}\n")
        ensure
          finish(lane, key)
        end
      end
    end

    def next_job(lane)
      lane.mutex.synchronize do
        lane.changed.wait(lane.mutex) while lane.jobs.empty? && !@closed
        lane.thread = nil if lane.jobs.empty?
        lane.jobs.first
      end
    end

    def finish(lane, key)
      lane.mutex.synchronize do
        lane.jobs.shift
        lane.pending.delete(key) if (lane.pending[key] -= 1).zero?
        lane.changed.broadcast
      end
    end
  end
end
