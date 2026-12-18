# frozen_string_literal: true

require 'bundler/gem_tasks'
require 'bundler/audit/task'
require 'rspec/core/rake_task'
require 'rubocop/rake_task'

RSpec::Core::RakeTask.new(:spec)
RuboCop::RakeTask.new
Bundler::Audit::Task.new

task default: %i[rubocop spec bundle:audit]

namespace :benchmark do
  desc 'Write 1000 records of random strings to benchmarks/data.bin'
  task :data do
    require 'securerandom'

    data = Array.new(1000) do
      {
        array: Array.new(10) { SecureRandom.hex(1024) },
        hash: Array.new(10) { |index| [index, SecureRandom.hex(1024)] }.to_h
      }
    end
    File.binwrite('benchmarks/data.bin', Marshal.dump(data))
  end
end
