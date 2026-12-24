# frozen_string_literal: true

require "spec_helper"

module WeightedDispatchSpec
  class EchoWorker < Fractor::Worker
    def process(work)
      Fractor::WorkResult.new(result: work.input, work: work)
    end
  end
end

RSpec.describe "Weighted dispatch" do
  it "defaults work weight to 1 and accepts a custom weight" do
    expect(Fractor::Work.new("x").weight).to eq(1)
    expect(Fractor::Work.new("x", weight: 5).weight).to eq(5)
  end

  it "defers work while the in-flight weight reaches the weight budget" do
    queue = Queue.new
    workers = []
    ractors_map = {}
    manager = Fractor::WorkDistributionManager.new(
      queue, workers, ractors_map, weight_budget: 5
    )
    worker = Fractor::WrappedRactor.create("w1", WeightedDispatchSpec::EchoWorker)
    worker.start
    workers << worker
    manager.mark_worker_idle(worker)

    queue << Fractor::Work.new("a", weight: 5)
    queue << Fractor::Work.new("b", weight: 5)

    expect(manager.assign_work_to_worker(worker)).to be true
    expect(manager.in_flight_weight).to eq(5)
    expect(manager.assign_work_to_worker(worker)).to be false
    expect(queue.size).to eq(1)

    manager.complete_work(worker)

    expect(manager.in_flight_weight).to eq(0)
    expect(manager.assign_work_to_worker(worker)).to be true
  ensure
    worker&.close
  end
end
