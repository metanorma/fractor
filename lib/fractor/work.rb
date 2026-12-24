# frozen_string_literal: true

module Fractor
  # Base class for defining work items.
  # Contains the input data for a worker.
  class Work
    attr_reader :input, :timeout, :id, :ports, :weight

    # Initializes a new work item.
    #
    # @param input [Object] The input data for the worker
    # @param timeout [Numeric, nil] Optional per-work-item timeout in seconds.
    #   If nil, uses the worker's default timeout.
    # @param ports [Hash{Symbol => Ractor::Port}, nil] Optional per-job
    #   side-channel ports (Ruby 4+). The supervisor delivers each record sent
    #   to a port to record callbacks and closes the ports when the work item
    #   completes.
    # @param weight [Numeric, nil] Optional dispatch weight (default 1), used
    #   against the supervisor weight budget.
    def initialize(input, timeout: nil, ports: nil, weight: nil)
      @input = input
      @timeout = timeout
      @ports = ports || {}
      @weight = weight || 1
      # Captured here because object_id changes when the work item is copied
      # across a Ractor boundary, while the instance variable is preserved.
      @id = object_id
    end

    def to_s
      "Work: #{@input}"
    end

    # Provide detailed inspection of work item for debugging
    # @return [String] Detailed inspection string
    def inspect
      details = [
        "#<#{self.class.name}",
        "0x#{(object_id << 1).to_s(16)}",
        "@input=#{@input.inspect}",
        "@type=#{input.class.name}",
      ]
      details << "@timeout=#{@timeout.inspect}" if @timeout
      details.join(" ")
    end
  end
end
