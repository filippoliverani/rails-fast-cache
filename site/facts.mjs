// Every string here must appear in README.md as written: `npm run build` fails, naming it, when one
// does not. Change README.md and this file together. No other kind of value goes in this file.

export const install = {
  gemfile: "gem 'rails-fast-cache'",
  config: "config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'])",
  dropIn: "One line in `config/application.rb`, and `Rails.cache` stays the `ActiveSupport::Cache` store you already use",
  options: "Every option `config.cache_store` accepts works here, passed as keywords",
};

export const headline = [
  "On Redis with a 0.8 ms round trip, `Rails.cache.write` of a 20 KB fragment returns in 14 µs instead of 924 µs",
  "With the near cache on, a read takes 4.5 µs instead of 849 µs",
];

export const features = {
  nearCache: "config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], near_cache: { expires_in: 5 })",
  expire: [
    "Rails.cache.expire('products/42', race_condition_ttl: 10)",
    "Rails.cache.expire_matched('views/products*', race_condition_ttl: 10)",
    "RailsFastCache::ExpireJob.perform_later('views/products*', 'views/categories*', race_condition_ttl: 10)",
  ],
  coalesce: "config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], coalesce: false)",
  circuitBreaker: "config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], circuit_breaker: { error_threshold: 5, error_timeout: 5 })",
  jitter: "config.cache_store = RailsFastCache.store(:redis_cache_store, url: ENV['REDIS_URL'], expires_in_jitter: 0.05)",
  versioned: [
    "translations = Rails.cache.fetch_versioned('i18n/translations', revalidate_after: 5) { load_translations }",
    "Rails.cache.bump_version('i18n/translations')",
  ],
};

export const requirements = [
  "Ruby 3.2+",
  "Rails 7.1+",
  "Rails 8.1+ for `RailsFastCache::ExpireJob`",
  "MessagePack serializers for any custom class you cache",
  "The client gem your store needs, as in plain Rails: `redis` for `:redis_cache_store`, `dalli` for `:mem_cache_store`",
];

// Rows as README writes them; the page splits them into cells.
export const benchmark = {
  script: "`benchmarks/rails_fast_cache.rb` compares stock `RedisCacheStore` with this gem, alternating the sides for 7 runs",
  setup: "Medians in microseconds per call on Ruby 4.0 with YJIT and Rails 8.1, for a 20 KB HTML fragment",
  proxy: "`benchmarks/delay_proxy.rb` adds the network round trip",
  header: "| | Rails | rails-fast-cache | with near cache |",
  rows: [
    "| read, Redis on loopback | 38.4 | 38.2 | 0.95 |",
    "| read, 0.8 ms round trip | 849 | 839 | 4.5 |",
    "| `read_multi` of 10 keys, loopback | 124 | 110 | 8.5 |",
    "| `read_multi` of 10 keys, 0.8 ms round trip | 1201 | 1160 | 39.9 |",
    "| write as the caller sees it, loopback | 56.4 | 3.4 | 5.0 |",
    "| write as the caller sees it, 0.8 ms round trip | 924 | 14.2 | 21.0 |",
    "| write until stored, loopback | 57.2 | 13.8 | 15.3 |",
    "| write until stored, 0.8 ms round trip | 924 | 53.5 | 47.3 |",
  ],
};
