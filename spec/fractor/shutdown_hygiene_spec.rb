# frozen_string_literal: true

require "spec_helper"

module ShutdownHygieneSpec
  class EchoWorker < Fractor::Worker
    def process(work)
      Fractor::WorkResult.new(result: work.input, work: work)
    end
  end

  # Simulates stop being called while the supervisor is still starting workers
  class StopDuringStartSupervisor < Fractor::Supervisor
    def start_workers
      stop
      super
    end
  end
end

RSpec.describe "Shutdown hygiene" do
  it "returns without hanging when stop is called during start_workers" do
    supervisor = ShutdownHygieneSpec::StopDuringStartSupervisor.new(
      worker_pools: [
        { worker_class: ShutdownHygieneSpec::EchoWorker, num_workers: 1 },
      ],
    )
    supervisor.add_work_item(Fractor::Work.new(1))

    expect do
      Timeout.timeout(10) { supervisor.run }
    end.not_to raise_error

    expect(supervisor.results.results).to be_empty
    expect(supervisor.workers.all?(&:closed?)).to be true
  end

  it "removes the stale ractors_map entry of a closed worker by value", :ruby4 do
    queue = Queue.new
    workers = []
    ractors_map = {}
    manager = Fractor::WorkDistributionManager.new(queue, workers, ractors_map)
    worker = Fractor::WrappedRactor.create("dead", ShutdownHygieneSpec::EchoWorker)
    worker.start
    ractors_map[worker.ractor] = worker
    worker.send(:shutdown)
    deadline = Time.now + 2
    while Time.now < deadline && !worker.closed?
      sleep(0.01)
    end

    expect(manager.assign_work_to_worker(worker)).to be false
    expect(ractors_map).to be_empty
  end
end
