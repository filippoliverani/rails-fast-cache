#!/usr/bin/env ruby
# frozen_string_literal: true

require 'socket'

port = Integer(ARGV.fetch(0))
delay = Float(ARGV.fetch(1))

def connect(socket) = socket.tap { socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1) }

def forward(from, into, delay)
  loop do
    data = from.readpartial(65_536)
    sleep(delay)
    into.write(data)
  end
rescue IOError, SystemCallError
  into.close
end

server = TCPServer.new('127.0.0.1', port)
loop do
  client = connect(server.accept)
  redis = connect(TCPSocket.new('127.0.0.1', 6379))
  Thread.new { forward(client, redis, 0) }
  Thread.new { forward(redis, client, delay) }
end
