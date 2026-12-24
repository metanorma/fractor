# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

module WorkerLifecycleSpec
  class HooksWorker < Fractor::Worker
    def setup
      @setup_value = "setup"
      @jobs = 0
    end

    def process(work)
      @jobs += 1
      Fractor::WorkResult.new(result: "#{@setup_value}:#{@jobs}", work: work)
    end

    def reset!
      @jobs = 0
    end
  end

  class TeardownWorker < Fractor::Worker
    def process(work)
      @marker = work.input[:marker]
      Fractor::WorkResult.new(result: :ok, work: work)
    end

    def teardown
      File.write(@marker, "done") if @marker
    end
  end
end

RSpec.describe "Worker lifecycle hooks" do
  it "runs setup once and reset! after each job" do
    supervisor = Fractor::Supervisor.new(
      worker_pools: [
        { worker_class: WorkerLifecycleSpec::HooksWorker, num_workers: 1 },
      ],
    )
    supervisor.add_work_items([Fractor::Work.new(1), Fractor::Work.new(2)])

    Timeout.timeout(10) { supervisor.run }

    expect(supervisor.results.results.map(&:result)).to eq(["setup:1", "setup:1"])
  end

  it "runs teardown inside the worker Ractor when it shuts down" do
    Dir.mktmpdir do |dir|
      marker = File.join(dir, "teardown")
      supervisor = Fractor::Supervisor.new(
        worker_pools: [
          { worker_class: WorkerLifecycleSpec::TeardownWorker, num_workers: 1 },
        ],
      )
      supervisor.add_work_item(Fractor::Work.new({ marker: marker }))

      Timeout.timeout(10) { supervisor.run }

      deadline = Time.now + 5
      sleep(0.01) until File.exist?(marker) || Time.now > deadline

      expect(File.exist?(marker)).to be true
      expect(File.read(marker)).to eq("done")
    end
  end
end
