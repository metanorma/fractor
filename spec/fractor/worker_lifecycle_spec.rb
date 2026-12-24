# frozen_string_literal: true

require "spec_helper"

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
      @port = work.input[:port]
      Fractor::WorkResult.new(result: :ok, work: work)
    end

    def teardown
      @port << :teardown if @port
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

  it "runs teardown inside the worker Ractor when it shuts down", :ruby4 do
    port = Ractor::Port.new
    wrapped_ractor = Fractor::WrappedRactor.create(
      "teardown-test",
      WorkerLifecycleSpec::TeardownWorker,
      response_port: Ractor::Port.new,
    )
    wrapped_ractor.start
    wrapped_ractor.send(Fractor::Work.new({ port: port }))
    wrapped_ractor.receive_message

    wrapped_ractor.send(:shutdown)

    expect(Timeout.timeout(2) { port.receive }).to eq(:teardown)
  ensure
    wrapped_ractor&.close
  end
end
