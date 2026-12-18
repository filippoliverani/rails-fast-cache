# frozen_string_literal: true

require 'spec_helper'

describe RailsFastCache::BrotliCompressor do
  describe '#deflate' do
    it 'compresses payload with Brotli' do
      deflated = described_class.deflate('test')

      expect(deflated).to start_with("\x02")
    end

    it 'follows the prefix with a Brotli stream of the payload' do
      expect(Brotli.inflate(described_class.deflate('test').byteslice(1..))).to eq('test')
    end
  end

  describe '#inflate' do
    it 'decompresses payload with Brotli' do
      inflated = described_class.inflate(described_class.deflate('test'))

      expect(inflated).to eq('test')
    end

    it 'decompresses a payload written by the Zlib compressor' do
      expect(described_class.inflate(Zlib.deflate('test'))).to eq('test')
    end

    it 'returns an uncompressed payload as it is' do
      expect(described_class.inflate('plain')).to eq('plain')
    end
  end
end
