# frozen_string_literal: true

require './lib/rails-fast-cache/version'

Gem::Specification.new do |s|
  s.name = 'rails-fast-cache'
  s.version = RailsFastCache::VERSION
  s.platform = Gem::Platform::RUBY
  s.required_ruby_version = '>= 3.2.0'
  s.license = 'MIT'

  s.authors = ['Filippo Liverani']
  s.email = ['1382917+filippoliverani@users.noreply.github.com']
  s.description = 'Your Rails cache store, with writes that run in the background and an optional near cache ' \
                  'that answers reads from process memory. When threads miss the same key, one runs the block ' \
                  'and the others wait for its value. On Redis, a circuit breaker stops calling the server ' \
                  'after repeated connection errors. Rails.cache stays the ActiveSupport::Cache store you ' \
                  'already use, with MessagePack and Brotli as defaults.'
  s.summary = 'Background writes, a near cache, miss coalescing and a Redis circuit breaker for Rails.cache'
  s.homepage = 'https://rails-fast-cache.filippoliverani.com'
  s.files = `git ls-files lib LICENSE.txt README.md`.split($RS)
  s.require_paths = ['lib']

  s.add_dependency 'activesupport', '>= 7.1'
  s.add_dependency 'brotli', '>= 0.4'
  s.add_dependency 'msgpack', '>= 1.7'
  s.metadata['rubygems_mfa_required'] = 'true'
  s.metadata['source_code_uri'] = 'https://github.com/filippoliverani/rails-fast-cache'
end
