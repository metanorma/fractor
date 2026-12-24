# frozen_string_literal: true

require "fileutils"
require_relative "../../examples/resilient_streaming/resilient_streaming"

RSpec.describe ResilientStreaming do
  describe ResilientStreaming::CompileWorker do
    let(:flaky_marker) { described_class::FLAKY_MARKER }
    let(:teardown_marker) { described_class::TEARDOWN_MARKER }

    before do
      FileUtils.rm_f(flaky_marker)
      FileUtils.rm_f(teardown_marker)
    end

    after do
      FileUtils.rm_f(flaky_marker)
      FileUtils.rm_f(teardown_marker)
    end

    it "fails once and then succeeds for a flaky item" do
      worker = described_class.new
      worker.setup
      work = Fractor::Work.new({ name: "appendix", flaky: true })

      first = worker.process(work)
      second = worker.process(work)

      expect(first.success?).to be false
      expect(second.success?).to be true
      expect(second.result).to eq("appendix: compiled")
    end

    it "streams records, retries a flaky item and runs teardown" do
      records = []
      supervisor = Fractor::Supervisor.new(
        worker_pools: [
          { worker_class: described_class, num_workers: 2 },
        ],
        max_retries: 1,
      )
      supervisor.on_record do |work, name, record|
        records << [work.input[:name], name, record]
      end

      %w[intro appendix].each do |name|
        supervisor.add_work_item(
          Fractor::Work.new(
            { name: name, flaky: name == "appendix" },
            ports: { log: Fractor::Port.new },
          ),
        )
      end

      Timeout.timeout(15) { supervisor.run }

      expect(supervisor.results.errors).to be_empty
      expect(supervisor.results.results.map(&:result))
        .to contain_exactly("intro: compiled", "appendix: compiled")
      expect(records).to include(["appendix", :log, [:start, "appendix"]])
      expect(records).to include(["appendix", :log, [:done, "appendix"]])
      expect(File.exist?(teardown_marker)).to be true
    end
  end
end
