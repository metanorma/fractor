# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

module ResilienceSpec
  class HealthyWorker < Fractor::Worker
    def process(work)
      Fractor::WorkResult.new(result: work.input * 2, work: work)
    end
  end

  class FlakyWorker < Fractor::Worker
    def process(work)
      marker = work.input[:marker]
      if File.exist?(marker)
        Fractor::WorkResult.new(result: "ok", work: work)
      else
        File.write(marker, "seen")
        Fractor::WorkResult.new(error: "transient failure", work: work)
      end
    end
  end

  class AlwaysFailWorker < Fractor::Worker
    def process(work)
      Fractor::WorkResult.new(error: "always fails", work: work)
    end
  end

  class FatalInitWorker < Fractor::Worker
    def initialize(name: nil, **options)
      super
      Ractor.receive
      raise SystemExit, "fatal error during worker initialization"
    end
  end

  class RespawnOnceWorker < Fractor::Worker
    MARKER = File.join(Dir.tmpdir,
                       "fractor_respawn_#{Process.pid}_#{rand(1_000_000)}").freeze

    def setup
      if File.exist?(MARKER)
        @ready = true
      else
        File.write(MARKER, "1")
        raise SystemExit, "fatal setup on first start"
      end
    end

    def process(work)
      Fractor::WorkResult.new(result: work.input * 2, work: work)
    end
  end
end

RSpec.describe "Pool resilience" do
  describe "retries" do
    it "retries a failed work item and records the eventual success" do
      Dir.mktmpdir do |dir|
        marker = File.join(dir, "marker")
        supervisor = Fractor::Supervisor.new(
          worker_pools: [
            { worker_class: ResilienceSpec::FlakyWorker, num_workers: 1 },
          ],
          max_retries: 1,
        )
        supervisor.add_work_item(Fractor::Work.new({ marker: marker }))

        Timeout.timeout(10) { supervisor.run }

        expect(supervisor.results.results.map(&:result)).to eq(["ok"])
        expect(supervisor.results.errors).to be_empty
      end
    end

    it "records the failure once retries are exhausted" do
      supervisor = Fractor::Supervisor.new(
        worker_pools: [
          { worker_class: ResilienceSpec::AlwaysFailWorker, num_workers: 1 },
        ],
        max_retries: 2,
      )
      supervisor.add_work_item(Fractor::Work.new(1))

      Timeout.timeout(10) { supervisor.run }

      expect(supervisor.results.results).to be_empty
      expect(supervisor.results.errors.size).to eq(1)
      expect(supervisor.results.errors.first.error).to eq("always fails")
    end
  end

  describe "dead worker recovery" do
    it "requeues in-flight work from a dead worker and completes it" do
      supervisor = Fractor::Supervisor.new(
        worker_pools: [
          { worker_class: ResilienceSpec::FatalInitWorker, num_workers: 1 },
          { worker_class: ResilienceSpec::HealthyWorker, num_workers: 1 },
        ],
      )
      supervisor.add_work_item(Fractor::Work.new(21))

      Timeout.timeout(10) { supervisor.run }

      expect(supervisor.results.results.map(&:result)).to eq([42])
      expect(supervisor.results.errors).to be_empty
      expect(supervisor.workers.map(&:worker_class))
        .not_to include(ResilienceSpec::FatalInitWorker)
    end
  end

  describe "automatic respawn" do
    it "replaces a worker that dies during an active run" do
      marker = ResilienceSpec::RespawnOnceWorker::MARKER
      FileUtils.rm_f(marker)

      supervisor = Fractor::Supervisor.new(
        worker_pools: [
          { worker_class: ResilienceSpec::RespawnOnceWorker, num_workers: 1 },
        ],
        respawn_workers: true,
        max_respawns: 1,
      )
      supervisor.add_work_item(Fractor::Work.new(21))

      Timeout.timeout(10) { supervisor.run }

      expect(supervisor.results.results.map(&:result)).to eq([42])
      expect(supervisor.results.errors).to be_empty
      expect(supervisor.workers.size).to eq(1)
      expect(supervisor.workers.first.name).to include("respawn-1")
    ensure
      FileUtils.rm_f(marker) if marker
    end
  end

  describe "respawn" do
    it "spawns a replacement worker up to max_respawns" do
      supervisor = Fractor::Supervisor.new(
        worker_pools: [
          { worker_class: ResilienceSpec::HealthyWorker, num_workers: 1 },
        ],
        respawn_workers: true,
        max_respawns: 1,
      )
      supervisor.start_workers
      expect(supervisor.workers.size).to eq(1)

      replacement = supervisor.respawn_worker(ResilienceSpec::HealthyWorker)

      expect(replacement).to be_a(Fractor::WrappedRactor)
      expect(supervisor.workers.size).to eq(2)
      expect(supervisor.respawn_worker(ResilienceSpec::HealthyWorker)).to be_nil
    ensure
      supervisor&.workers&.each { |worker| worker.send(:shutdown) }
    end

    it "does not respawn by default" do
      supervisor = Fractor::Supervisor.new(
        worker_pools: [
          { worker_class: ResilienceSpec::HealthyWorker, num_workers: 1 },
        ],
      )
      supervisor.start_workers

      expect(supervisor.respawn_worker(ResilienceSpec::HealthyWorker)).to be_nil
    ensure
      supervisor&.workers&.each { |worker| worker.send(:shutdown) }
    end
  end
end
