# frozen_string_literal: true

module Fractor
  # Cross-version side-channel port for Fractor::Work#ports.
  #
  # On Ruby 4.0+, Fractor::Port is Ractor::Port. On Ruby 3.x it streams
  # records through the worker's Ractor.yield channel; the supervisor's main
  # loop routes each record to the on_record callbacks.
  if RUBY_VERSION >= "4.0.0"
    Port = Ractor::Port
  else
    class Port
      # Stable identity preserved when the port is copied into a worker Ractor.
      attr_reader :id

      def initialize
        @id = object_id
        @closed = false
      end

      # Send a record to the supervisor's record callbacks. Must be called from
      # inside a worker Ractor.
      def <<(record)
        raise Ractor::ClosedError, "port is closed" if @closed

        Ractor.yield({ type: :record, port_id: @id, record: record })
      end

      def close
        @closed = true
        self
      end

      def closed?
        @closed
      end
    end
  end
end
