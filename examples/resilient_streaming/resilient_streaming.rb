#!/usr/bin/env ruby
# frozen_string_literal: true

# =============================================================================
# Resilient Streaming Example - New Supervisor Features
# =============================================================================
#
# Demonstrates the cross-version supervisor features:
# - Side-channel ports (Fractor::Port) streaming records to on_record
# - Worker lifecycle hooks (setup / reset! / teardown)
# - Retries for failed work items (max_retries)
# - Weighted dispatch (weight + weight_budget)
# - Worker respawn configuration (respawn_workers / max_respawns)
#
# Works identically on Ruby 3.x (Ractor.yield) and Ruby 4.0+ (Ractor::Port).
#
# HOW TO RUN:
#   ruby examples/resilient_streaming/resilient_streaming.rb
# =============================================================================

require "tmpdir"
require_relative "../../lib/fractor"

module ResilientStreaming
  class CompileWorker < Fractor::Worker
    FLAKY_MARKER = File.join(
      Dir.tmpdir, "fractor_resilient_compile_#{Process.pid}"
    ).freeze
    TEARDOWN_MARKER = File.join(
      Dir.tmpdir, "fractor_resilient_teardown_#{Process.pid}"
    ).freeze

    def setup
      @jobs = 0
    end

    def process(work)
      @jobs += 1
      log = work.ports[:log]
      log << [:start, work.input[:name]] if log

      if work.input[:flaky] && !File.exist?(FLAKY_MARKER)
        File.write(FLAKY_MARKER, "1")
        return Fractor::WorkResult.new(
          error: "transient compile failure", work: work
        )
      end

      log << [:done, work.input[:name]] if log
      Fractor::WorkResult.new(
        result: "#{work.input[:name]}: compiled", work: work
      )
    end

    def reset!
      # Per-job state would be cleared here; @jobs intentionally survives.
    end

    def teardown
      File.write(TEARDOWN_MARKER, "done")
    end
  end
end

if __FILE__ == $PROGRAM_NAME
  flaky_marker = ResilientStreaming::CompileWorker::FLAKY_MARKER
  teardown_marker = ResilientStreaming::CompileWorker::TEARDOWN_MARKER

  begin
    records = []
    supervisor = Fractor::Supervisor.new(
      worker_pools: [
        { worker_class: ResilientStreaming::CompileWorker, num_workers: 2 },
      ],
      max_retries: 1,
      weight_budget: 4,
      respawn_workers: true,
      max_respawns: 2,
    )
    supervisor.on_record do |work, name, record|
      records << [work.input[:name], name, record]
    end

    inputs = [
      { name: "intro", weight: 1 },
      { name: "guide", weight: 2 },
      { name: "appendix", weight: 1, flaky: true },
    ]
    inputs.each do |input|
      supervisor.add_work_item(
        Fractor::Work.new(
          input,
          ports: { log: Fractor::Port.new },
          weight: input[:weight],
        ),
      )
    end

    supervisor.run

    puts "Results:"
    supervisor.results.results.each do |result|
      puts "  #{result.result}"
    end
    puts "Errors: #{supervisor.results.errors.size}"
    puts "Records:"
    records.each do |name, port, record|
      puts "  [#{port}] #{name}: #{record.inspect}"
    end
    puts "Teardown ran: #{File.exist?(teardown_marker)}"
  ensure
    [flaky_marker, teardown_marker].each do |file|
      File.delete(file) if File.exist?(file)
    end
  end
end
