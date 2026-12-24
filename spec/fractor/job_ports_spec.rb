# frozen_string_literal: true

require "spec_helper"

module JobPortsSpec
  class DocWorker < Fractor::Worker
    def process(work)
      log = work.ports[:log]
      log << [:start, work.input[:name]] if log
      log << [:done, work.input[:name]] if log
      Fractor::WorkResult.new(result: "compiled #{work.input[:name]}", work: work)
    end
  end
end

RSpec.describe "Job side-channel ports" do
  it "delivers records from a work item's port to record callbacks" do
    records = []
    supervisor = Fractor::Supervisor.new(
      worker_pools: [
        { worker_class: JobPortsSpec::DocWorker, num_workers: 1 },
      ],
    )
    supervisor.on_record do |work, name, record|
      records << [work.input[:name], name, record]
    end

    log_port = Fractor::Port.new
    supervisor.add_work_item(
      Fractor::Work.new({ name: "a" }, ports: { log: log_port }),
    )

    Timeout.timeout(10) { supervisor.run }

    expected = [
      ["a", :log, [:start, "a"]],
      ["a", :log, [:done, "a"]],
    ]
    expect(records).to eq(expected)
    expect(supervisor.results.results.map(&:result)).to eq(["compiled a"])
    expect(log_port.closed?).to be true
  end

  it "accepts a raw Ractor::Port on Ruby 4", :ruby4 do
    records = []
    supervisor = Fractor::Supervisor.new(
      worker_pools: [
        { worker_class: JobPortsSpec::DocWorker, num_workers: 1 },
      ],
    )
    supervisor.on_record do |_work, name, record|
      records << [name, record]
    end

    log_port = Ractor::Port.new
    supervisor.add_work_item(
      Fractor::Work.new({ name: "b" }, ports: { log: log_port }),
    )

    Timeout.timeout(10) { supervisor.run }

    expect(records).to eq([[:log, [:start, "b"]], [:log, [:done, "b"]]])
    expect(log_port.closed?).to be true
  end

  it "exposes an empty ports hash by default and accepts named ports" do
    plain = Fractor::Work.new("x")
    named = Fractor::Work.new("x", ports: { log: Fractor::Port.new })

    expect(plain.ports).to eq({})
    expect(named.ports.keys).to eq([:log])
  end
end
