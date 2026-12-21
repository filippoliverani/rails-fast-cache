# frozen_string_literal: true

require 'rubygems'
require 'bundler/setup'

require_relative '../lib/rails-fast-cache'

Dir[File.join(__dir__, 'support', '**', '*.rb')].each { |file| require file }
