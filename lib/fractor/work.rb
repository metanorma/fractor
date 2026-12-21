# frozen_string_literal: true

module Fractor
  # Base class for defining work items.
  # Contains the input data for a worker.
  class Work
    attr_reader :input, :timeout, :id

    # Initializes a new work item.
    #
    # @param input [Object] The input data for the worker
    # @param timeout [Numeric, nil] Optional per-work-item timeout in seconds.
    #   If nil, uses the worker's default timeout.
    def initialize(input, timeout: nil)
      @input = input
      @timeout = timeout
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
