# frozen_string_literal: true

require_relative "main_loop_handler"

module Fractor
  # Ruby 4.0+ specific implementation of MainLoopHandler.
  # Uses Ractor::Port for worker communication.
  class MainLoopHandler4 < MainLoopHandler
    # Run the main event loop for Ruby 4.0+.
    def run_loop
      loop do
        # Build mapping of response ports to workers for message routing
        # REBUILD ON EACH ITERATION to handle terminated workers
        port_to_worker = build_port_to_worker_map

        # Remove workers whose Ractors terminated, requeueing their in-flight work
        reap_terminated_workers(port_to_worker)

        processed_count = get_processed_count

        # Check loop termination condition
        break unless should_continue_running?(processed_count)

        log_processing_status(processed_count)

        active_items = get_active_items(port_to_worker)
        record_ports = job_record_ports
        active_items.concat(record_ports.keys)

        # Check for new work from callbacks if in continuous mode
        process_work_callbacks if continuous_mode? && @supervisor.callback_registry.has_work_callbacks?

        # Handle edge cases - break if edge case handler indicates we should
        next if handle_edge_cases_with_ports(active_items, port_to_worker,
                                             processed_count)

        # Wait for next message from any active ractor or port
        ready_item, message = select_from_mixed(active_items, port_to_worker)
        next unless ready_item

        # Deliver a side-channel record to the record callbacks
        if (record_owner = record_ports[ready_item])
          deliver_record(record_owner[0], record_owner[1], message)
          next
        end

        # A worker Ractor terminated; drain its queued responses and remove it
        if message.nil? && ready_item.is_a?(Ractor)
          handle_terminated_ractor(ready_item, port_to_worker)
          next
        end
        next unless message

        # Process the received message
        process_message_40(ready_item, message, port_to_worker)
      end

      puts "Main loop finished." if @debug

      # Clean up ractors map after batch mode completion
      cleanup_ractors_map unless continuous_mode?
    end

    # Clean up the ractors map after batch processing.
    # In Ruby 4.0, we simply clear the map to allow garbage collection.
    # The main loop already attempted to shut down workers properly.
    #
    # @return [void]
    def cleanup_ractors_map
      return if ractors_map.empty?

      puts "Cleaning up ractors map (#{ractors_map.size} entries)..." if @debug

      # Simply clear the map without trying to interact with ractors
      # The main loop already attempted to shut down workers properly
      ractors_map.clear

      # Force garbage collection to help clean up orphaned ractors
      GC.start
      puts "Ractors map cleared and GC forced." if @debug
    end

    private

    # Build mapping of response ports to workers.
    # This is needed to route messages from ports back to workers.
    # Skips workers whose ractors have terminated to avoid blocking on closed ports.
    #
    # @return [Hash] Mapping of Ractor::Port => WrappedRactor
    def build_port_to_worker_map
      port_map = {}
      ractors_map.each_value do |wrapped_ractor|
        next unless wrapped_ractor.is_a?(WrappedRactor4)

        # Skip workers whose ractors have terminated
        next if wrapped_ractor.closed?

        port = wrapped_ractor.response_port
        port_map[port] = wrapped_ractor if port
      end
      port_map
    end

    # Get list of active items for Ractor.select (Ruby 4.0+).
    # Includes both response ports and the worker Ractors themselves.
    # Selecting on the Ractors lets the loop notice a worker that died with
    # an uncaught exception (Ractor::RemoteError) instead of blocking forever.
    # Derived from the same port-to-worker map used to check liveness so a
    # worker cannot disappear between the liveness check and the select list.
    #
    # @param port_to_worker [Hash] Mapping of Ractor::Port => WrappedRactor
    # @return [Array] List of Ractor::Port and Ractor objects
    def get_active_items(port_to_worker)
      items = []

      # Add response ports and worker ractors for all live workers
      port_to_worker.each do |port, wrapped_ractor|
        items << port
        items << wrapped_ractor.ractor if wrapped_ractor.ractor
      end

      # Add wakeup ractor/port if in continuous mode
      # CRITICAL: Always include wakeup port in continuous mode to ensure
      # the main loop can be unblocked for shutdown, even without callbacks.
      if continuous_mode? && wakeup_ractor && wakeup_port
        items << wakeup_port
      end

      items
    end

    # Get list of active ractors for compatibility with Ruby 3.x tests.
    # In Ruby 4.0, returns the actual ractor objects (not ports).
    #
    # @return [Array<Ractor>] List of active Ractor objects
    def get_active_ractors
      # CRITICAL: Always include wakeup ractor in continuous mode to ensure
      # the main loop can be unblocked for shutdown, even without callbacks.
      ractors_map.keys.reject do |ractor|
        ractor == wakeup_ractor && !continuous_mode?
      end
    end

    # Check for new work from callbacks in continuous mode.
    #
    # @return [void]
    def process_work_callbacks
      new_work = @supervisor.callback_registry.process_work_callbacks
      if new_work && !new_work.empty?
        @supervisor.add_work_items(new_work)
        puts "Work source provided #{new_work.size} new items" if @debug

        # Distribute work to idle workers
        distributed = work_distribution_manager.distribute_to_idle_workers
        puts "Distributed work to #{distributed} idle workers" if @debug && distributed.positive?
      end
    end

    # Handle edge cases like no active workers or empty queue.
    # Overload for compatibility with tests (2-argument version).
    #
    # @param active_ractors [Array<Ractor>] List of active ractors
    # @param processed_count [Integer] Current number of processed items
    # @return [Boolean] true if should break from loop
    def handle_edge_cases(active_ractors, processed_count)
      # For Ruby 4.0 compatibility with tests:
      # Use the active_ractors array directly since tests pass it in
      # In normal operation, this would be derived from ractors_map

      # In continuous mode, if no active ractors and shutting down, exit loop
      if active_ractors.empty? && @shutting_down
        puts "No active ractors during shutdown, exiting main loop" if @debug
        return true
      end

      # Break if no active ractors and queue is empty, but work remains
      if active_ractors.empty? && work_queue.empty? && !continuous_mode? && processed_count < total_work_count
        puts "Warning: No active ractors and queue is empty, but not all work is processed. Exiting loop." if @debug
        return true
      end

      # In continuous mode, just wait if no active ractors but keep running
      if active_ractors.empty?
        return true unless continuous_mode?

        sleep(0.1) # Small delay to avoid CPU spinning
        return false # Continue to next iteration
      end

      false # There are active ractors, continue the loop
    end

    # Handle edge cases like no active workers or empty queue (3-argument version).
    #
    # @param _active_items [Array] List of active ports/ractors
    # @param port_to_worker [Hash] Mapping of ports to workers
    # @param processed_count [Integer] Current number of processed items
    # @return [Boolean] true if should break from loop
    def handle_edge_cases_with_ports(_active_items, port_to_worker,
processed_count)
      # Count active workers (those with response ports)
      active_worker_count = port_to_worker.size

      # In continuous mode, if no active workers and shutting down, exit loop
      if active_worker_count.zero? && @shutting_down
        puts "No active workers during shutdown, exiting main loop" if @debug
        return true
      end

      # Break if no active workers and queue is empty, but work remains
      if active_worker_count.zero? && work_queue.empty? && !continuous_mode? && processed_count < total_work_count
        puts "Warning: No active workers and queue is empty, but not all work is processed. Exiting loop." if @debug
        return true
      end

      # In continuous mode, just wait if no active workers but keep running
      if active_worker_count.zero?
        return true unless continuous_mode?

        sleep(0.1) # Small delay to avoid CPU spinning
        return false # Continue to next iteration
      end

      false
    end

    # Wait for a message from any active ractor or port (Ruby 4.0+).
    # In Ruby 4.0, we select from a mix of response ports and ractors.
    #
    # @param active_items [Array] List of active ports/ractors
    # @param port_to_worker [Hash] Mapping of ports to workers
    # @return [Array] ready_item and message, or nil if should continue
    def select_from_mixed(active_items, port_to_worker)
      # In Ruby 4.0, we use Ractor.select on ports (and potentially ractors)
      # The response ports receive :result and :error messages
      # The wakeup ractor (if present) receives wakeup signals

      return nil, nil if active_items.empty?

      ready_item, message = Ractor.select(*active_items)

      # Debug: log what we received
      if @debug
        if ready_item.equal?(wakeup_port)
          puts "DEBUG: Received from wakeup_port: #{message.inspect}"
        elsif ready_item.is_a?(Ractor::Port)
          worker = port_to_worker[ready_item]
          puts "DEBUG: Received from port: #{worker&.name || 'unknown'}, message: #{message.inspect}"
        else
          puts "DEBUG: Received from ractor: #{ready_item.inspect}, message: #{message.inspect}"
        end
      end

      # Check if this is the wakeup port (use equal? for identity comparison)
      if wakeup_port && ready_item.equal?(wakeup_port)
        puts "Wakeup signal received: #{message[:message]}" if @debug
        # Remove wakeup ractor from map if shutting down
        if message && message[:message] == :shutdown
          ractors_map.delete(wakeup_ractor)
          @supervisor.instance_variable_set(:@wakeup_ractor, nil)
        end
        # Return nil to indicate we should continue to next iteration
        return nil, nil
      end

      [ready_item, message]
    rescue Ractor::RemoteError => e
      # A worker Ractor died with an uncaught exception. Drain any
      # responses it sent before dying, remove only that worker, and
      # requeue its in-flight work so healthy workers keep running.
      puts "Ractor::RemoteError in select: #{e.message}. Removing dead worker." if @debug
      handle_terminated_ractor(e.ractor, port_to_worker)

      # Return nil to continue the loop with updated active_items
      [nil, nil]
    rescue Ractor::ClosedError, Ractor::Error => e
      # A closed response port makes Ractor.select raise immediately. Remove
      # only the workers whose port is actually closed, requeueing their
      # in-flight work; healthy workers are left intact.
      puts "Ractor::Error in select: #{e.class} - #{e.message}. Cleaning up closed ports." if @debug

      closed_ports = active_items.select do |item|
        item.is_a?(Ractor::Port) && item.closed?
      end
      raise if closed_ports.empty?

      closed_ports.each do |port|
        wrapped_ractor = port_to_worker[port]
        next unless wrapped_ractor

        puts "Removing worker with closed port: #{wrapped_ractor.name}" if @debug
        remove_worker(wrapped_ractor, port_to_worker)
      end

      # Return nil to continue the loop with updated active_items
      [nil, nil]
    rescue StandardError => e
      # Catch any other unexpected errors and re-raise with context
      puts "Unexpected error in select_from_mixed: #{e.class} - #{e.message}" if @debug
      puts e.backtrace.first(5) if @debug
      raise
    end

    # Remove workers whose Ractors have terminated, requeueing any in-flight
    # work they were processing so another worker can pick it up.
    #
    # @param port_to_worker [Hash] Mapping of Ractor::Port => WrappedRactor
    # @return [void]
    def reap_terminated_workers(port_to_worker)
      workers.dup.each do |wrapped_ractor|
        next unless wrapped_ractor.is_a?(WrappedRactor)
        next unless wrapped_ractor.closed?

        puts "Removing terminated worker: #{wrapped_ractor.name}" if @debug
        remove_worker(wrapped_ractor, port_to_worker)
      end
    end

    # Handle a worker Ractor that terminated: drain any responses it queued
    # before exiting so they are not lost, then remove the worker from the
    # active pool.
    #
    # @param ractor [Ractor] The terminated worker Ractor
    # @param port_to_worker [Hash] Mapping of Ractor::Port => WrappedRactor
    # @return [void]
    def handle_terminated_ractor(ractor, port_to_worker)
      wrapped_ractor = ractors_map[ractor]
      unless wrapped_ractor.is_a?(WrappedRactor)
        ractors_map.delete(ractor)
        return
      end

      drain_worker_responses(wrapped_ractor, port_to_worker)
      remove_worker(wrapped_ractor, port_to_worker)
    end

    # Process responses a terminated worker wrote to its response port before
    # exiting. Closing the port lets Ractor.select return queued messages and
    # then raise Ractor::ClosedError once the port is empty.
    #
    # @param wrapped_ractor [WrappedRactor] The terminated worker
    # @param port_to_worker [Hash] Mapping of Ractor::Port => WrappedRactor
    # @return [void]
    def drain_worker_responses(wrapped_ractor, port_to_worker)
      port = wrapped_ractor.response_port
      return unless port && !port.closed?

      port.close
      loop do
        _ready, message = Ractor.select(port)
        process_message_40(port, message, port_to_worker) if message
      end
    rescue Ractor::ClosedError
      nil
    end

    # Remove a worker from the active pool and requeue any work item it was
    # processing so another worker can pick it up.
    #
    # @param wrapped_ractor [WrappedRactor] The worker to remove
    # @param port_to_worker [Hash] Mapping of Ractor::Port => WrappedRactor
    # @return [void]
    def remove_worker(wrapped_ractor, port_to_worker)
      ractor = wrapped_ractor.ractor
      if ractor
        ractors_map.delete(ractor)
      else
        ractors_map.delete_if { |_key, value| value.equal?(wrapped_ractor) }
      end
      workers.delete(wrapped_ractor)
      port_to_worker.delete(wrapped_ractor.response_port)

      work_distribution_manager&.mark_worker_busy(wrapped_ractor)
      requeued = work_distribution_manager&.requeue_in_flight_work(wrapped_ractor)
      work_distribution_manager&.distribute_to_idle_workers if requeued
      respawn_after_removal(wrapped_ractor.worker_class)
    end

    # Spawn a replacement worker when the run is still active and respawning
    # is enabled.
    #
    # @param worker_class [Class] The worker class of the removed worker
    # @return [void]
    def respawn_after_removal(worker_class)
      return if @shutting_down
      return unless continuous_mode? || get_processed_count < total_work_count

      @supervisor.respawn_worker(worker_class)
    end

    # Collect the side-channel ports of the work items currently in flight.
    #
    # @return [Hash] Mapping of Ractor::Port => [Fractor::Work, Symbol]
    def job_record_ports
      port_map = {}
      manager = work_distribution_manager
      return port_map unless manager

      workers.each do |wrapped_ractor|
        work_item = manager.in_flight_work(wrapped_ractor)
        next unless work_item.respond_to?(:ports)

        work_item.ports.each do |name, port|
          next if port.closed?

          port_map[port] = [work_item, name]
        end
      end
      port_map
    end

    # Deliver a record from a job side-channel port to record callbacks.
    #
    # @param work [Fractor::Work] The work item the port belongs to
    # @param name [Symbol] The port name
    # @param record [Object] The record sent by the worker
    # @return [void]
    def deliver_record(work, name, record)
      record_callbacks.each do |callback|
        callback.call(work, name, record)
      rescue StandardError => e
        puts "Error in record callback: #{e.message}" if @debug
      end
    end

    # Drain any records left on the completed work item's side-channel ports,
    # then close the ports.
    #
    # @param _wrapped_ractor [WrappedRactor] The worker
    # @param work_result [WorkResult] The completed result
    # @return [void]
    def after_work_completed(_wrapped_ractor, work_result)
      work = work_result&.work
      return unless work.respond_to?(:ports)

      work.ports.each do |name, port|
        drain_record_port(work, name, port)
      end
    end

    # Drain a single side-channel port: close it, deliver queued records and
    # stop when the port reports ClosedError.
    #
    # @param work [Fractor::Work] The work item the port belongs to
    # @param name [Symbol] The port name
    # @param port [Ractor::Port] The side-channel port
    # @return [void]
    def drain_record_port(work, name, port)
      return if port.closed?

      port.close
      loop do
        _ready, record = Ractor.select(port)
        deliver_record(work, name, record)
      end
    rescue Ractor::ClosedError
      nil
    end

    # Process a message from a ractor or port (Ruby 4.0+).
    # Most messages come through response ports in Ruby 4.0.
    #
    # @param ready_item [Ractor::Port, Ractor] The port or ractor that sent the message
    # @param message [Hash] The message received
    # @param port_to_worker [Hash] Mapping of ports to workers
    # @return [void]
    def process_message_40(ready_item, message, port_to_worker)
      # Find the corresponding WrappedRactor instance
      if ready_item.is_a?(Ractor::Port)
        # Message from a response port - look up worker
        wrapped_ractor = port_to_worker[ready_item]
        unless wrapped_ractor
          puts "Warning: Received message from unknown port: #{ready_item}. Ignoring." if @debug
          return
        end
      else
        # Message from a ractor (e.g., initialize, shutdown acknowledgment)
        wrapped_ractor = ractors_map[ready_item]
        unless wrapped_ractor
          puts "Warning: Received message from unknown Ractor: #{ready_item}. Ignoring." if @debug
          ractors_map.delete(ready_item)
          return
        end
      end

      # Guard against nil messages (indicates closed port/ractor)
      if message.nil?
        puts "Warning: Received nil message from #{wrapped_ractor.name}. Port/Ractor likely closed." if @debug
        ractors_map.delete(wrapped_ractor.ractor)
        workers.delete(wrapped_ractor)
        port_to_worker.delete(ready_item) if ready_item.is_a?(Ractor::Port)
        return
      end

      puts "Selected from: #{wrapped_ractor.name}, Message Type: #{message[:type]}" if @debug

      # Route to appropriate message handler
      case message[:type]
      when :initialize
        handle_initialize_message(wrapped_ractor)
      when :shutdown
        handle_shutdown_message(wrapped_ractor.ractor, wrapped_ractor)
      when :result
        handle_result_message(wrapped_ractor, message)
      when :error
        handle_error_message(wrapped_ractor, message)
      else
        puts "Unknown message type received: #{message[:type]} from #{wrapped_ractor.name}" if @debug
      end
    end
  end
end
