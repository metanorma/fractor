# frozen_string_literal: true

require_relative "main_loop_handler"

module Fractor
  # Ruby 3.x specific implementation of MainLoopHandler.
  # Uses Ractor.yield for worker communication.
  class MainLoopHandler3 < MainLoopHandler
    # Run the main event loop for Ruby 3.x.
    def run_loop
      loop do
        processed_count = get_processed_count

        # Check loop termination condition
        break unless should_continue_running?(processed_count)

        # Remove workers whose Ractors terminated, requeueing their in-flight
        # work and respawning replacements when enabled
        reap_terminated_workers

        log_processing_status(processed_count)

        active_ractors = get_active_ractors

        # Check for new work from callbacks if in continuous mode
        process_work_callbacks if continuous_mode? && @supervisor.callback_registry.has_work_callbacks?

        # Handle edge cases - break if edge case handler indicates we should
        next if handle_edge_cases(active_ractors, processed_count)

        # Wait for next message from any active ractor
        ready_ractor_obj, message = select_from_ractors(active_ractors)
        next unless ready_ractor_obj && message

        # Process the received message
        process_message(ready_ractor_obj, message)
      end

      puts "Main loop finished." if @debug

      return if continuous_mode?

      # Shut down remaining workers and consume their shutdown
      # acknowledgments so their teardown hooks run before returning
      shutdown_batch_workers
      cleanup_ractors_map
    end

    private

    # Get list of active ractors for Ractor.select (Ruby 3.x).
    # Excludes wakeup ractor unless in continuous mode with callbacks.
    #
    # @return [Array<Ractor>]
    def get_active_ractors
      ractors_map.keys.reject do |ractor|
        ractor == wakeup_ractor && !(continuous_mode? && @supervisor.callback_registry.has_work_callbacks?)
      end
    end

    # Remove workers whose Ractors have terminated, requeueing their
    # in-flight work and respawning replacements when enabled.
    #
    # @return [void]
    def reap_terminated_workers
      workers.dup.each do |wrapped_ractor|
        next unless wrapped_ractor.is_a?(WrappedRactor)
        next unless wrapped_ractor.closed?

        puts "Removing terminated worker: #{wrapped_ractor.name}" if @debug
        remove_worker(wrapped_ractor)
      end
    end

    # Remove a dead worker after Ractor.select raised for it.
    #
    # @param ractor [Ractor, nil] The dead Ractor reported by the error
    # @return [void]
    def handle_dead_ractor(ractor)
      wrapped_ractor = ractor ? ractors_map[ractor] : nil
      unless wrapped_ractor.is_a?(WrappedRactor)
        wrapped_ractor = workers.find(&:closed?)
      end

      if wrapped_ractor
        remove_worker(wrapped_ractor)
      elsif ractor
        ractors_map.delete(ractor)
      end
    end

    # Shut down all workers after batch processing completes. Ruby 3.x workers
    # block inside Ractor.yield when acknowledging shutdown, so the main loop
    # must consume those acknowledgments for the workers to reach their
    # teardown hooks and terminate.
    #
    # @param timeout [Numeric] Maximum seconds to wait for workers to close
    # @return [void]
    def shutdown_batch_workers(timeout: 5)
      workers.dup.each do |worker|
        next if worker.closed?

        begin
          worker.send(:shutdown)
        rescue StandardError
          nil
        end
      end

      deadline = Time.now + timeout
      until workers.all?(&:closed?)
        break if Time.now >= deadline

        active = ractors_map.keys.select do |ractor|
          ractors_map[ractor].is_a?(WrappedRactor)
        end
        if active.empty?
          sleep(0.005)
          next
        end

        begin
          ready_ractor, message = Ractor.select(*active)
          process_message(ready_ractor, message) if message
        rescue Ractor::RemoteError => e
          handle_dead_ractor(e.ractor)
        rescue Ractor::ClosedError, Ractor::Error
          sleep(0.005)
        end
      end
      workers.each(&:closed?)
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
    #
    # @param active_ractors [Array<Ractor>] List of active ractors
    # @param processed_count [Integer] Current number of processed items
    # @return [Boolean] true if should break from loop
    def handle_edge_cases(active_ractors, processed_count)
      # In continuous mode, if no active ractors and shutting down, exit loop
      if active_ractors.empty? && @shutting_down
        puts "No active ractors during shutdown, exiting main loop" if @debug
        return true
      end

      # Break if no active workers and queue is empty, but work remains (indicates potential issue)
      if active_ractors.empty? && work_queue.empty? && !continuous_mode? && processed_count < total_work_count
        puts "Warning: No active workers and queue is empty, but not all work is processed. Exiting loop." if @debug
        return true
      end

      # In continuous mode, just wait if no active ractors but keep running
      if active_ractors.empty?
        return true unless continuous_mode?

        sleep(0.1) # Small delay to avoid CPU spinning
        return false # Continue to next iteration
      end

      false
    end

    # Wait for a message from any active ractor (Ruby 3.x).
    # Uses a timeout on Windows Ruby 3.4 to detect stuck ractors.
    # A dead worker raises Ractor::RemoteError from Ractor.select; the dead
    # worker is removed, its in-flight work requeued and (when enabled) a
    # replacement respawned.
    #
    # @param active_ractors [Array<Ractor>] List of active ractors to select from
    # @return [Array] ready_ractor_obj and message, or nil if should continue
    def select_from_ractors(active_ractors)
      ready_ractor_obj, message = begin
        if windows_ruby_34?
          Timeout.timeout(30) do
            Ractor.select(*active_ractors)
          end
        else
          Ractor.select(*active_ractors)
        end
      rescue Timeout::Error
        # Timeout indicates a ractor is stuck - identify and remove it
        handle_stuck_ractor(active_ractors)
        return nil, nil
      rescue Ractor::RemoteError => e
        puts "Ractor::RemoteError in select: #{e.message}. Removing dead worker." if @debug
        handle_dead_ractor(e.ractor)
        return nil, nil
      rescue Ractor::ClosedError, Ractor::Error => e
        puts "Ractor::Error in select: #{e.class} - #{e.message}. Cleaning up dead workers." if @debug
        closed_workers = workers.select(&:closed?)
        raise if closed_workers.empty?

        closed_workers.each { |worker| remove_worker(worker) }
        return nil, nil
      end

      # Check if this is the wakeup ractor
      if ready_ractor_obj == wakeup_ractor
        puts "Wakeup signal received: #{message[:message]}" if @debug
        # Remove wakeup ractor from map if shutting down
        if message[:message] == :shutdown
          ractors_map.delete(wakeup_ractor)
          @supervisor.instance_variable_set(:@wakeup_ractor, nil)
        end
        # Return nil to indicate we should continue to next iteration
        return nil, nil
      end

      [ready_ractor_obj, message]
    end
  end
end
