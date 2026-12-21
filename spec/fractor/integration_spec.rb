# frozen_string_literal: true

require "timeout"

RSpec.describe "Fractor Integration" do
  # Define test classes in a namespace to avoid pollution
  module IntegrationTest
    class MyWorker < Fractor::Worker
      def process(work)
        if work.input == 5
          # Return a Fractor::WorkResult for errors
          return Fractor::WorkResult.new(
            error: "Error processing work #{work.input}", work: work,
          )
        end

        calculated = work.input * 2
        # Return a Fractor::WorkResult for success
        Fractor::WorkResult.new(result: calculated, work: work)
      end
    end

    class MyWork < Fractor::Work
      def to_s
        "MyWork: #{@input}"
      end
    end

    class FatalErrorWorker < Fractor::Worker
      def process(_work)
        # rubocop:disable-next Lint/RaiseException
        raise Exception, "fatal non-StandardError"
      end
    end

    class SystemExitWorker < Fractor::Worker
      def process(_work)
        raise SystemExit, "worker aborted"
      end
    end

    class FatalOnOddWorker < Fractor::Worker
      def process(work)
        # rubocop:disable-next Lint/RaiseException
        raise Exception, "fatal on odd" if work.input.odd?

        Fractor::WorkResult.new(result: work.input * 2, work: work)
      end
    end
  end

  it "processes work items in parallel as shown in the sample" do
    # Create supervisor
    supervisor = Fractor::Supervisor.new(
      worker_pools: [
        { worker_class: IntegrationTest::MyWorker, num_workers: 2 },
      ],
    )

    # Add work items (1..10)
    work_items = (1..10).map { |i| IntegrationTest::MyWork.new(i) }
    supervisor.add_work_items(work_items)

    # Run the supervisor with a reasonable timeout
    Timeout.timeout(15) do
      supervisor.run
    end

    # Verify all work was processed
    processed_count = supervisor.results.results.size + supervisor.results.errors.size
    expect(processed_count).to eq(10)

    # Verify success results
    success_results = supervisor.results.results
    expect(success_results.size).to eq(9) # All except item with value 5

    # Check that successful results have the expected values (input * 2)
    success_results.each do |result|
      input = result.work.input
      expect(input).not_to eq(5) # Should not include the error case
      expect(result.result).to eq(input * 2)
    end

    # Verify error result
    error_results = supervisor.results.errors
    expect(error_results.size).to eq(1)
    expect(error_results.first.work.input).to eq(5)
    expect(error_results.first.error).to eq("Error processing work 5")
  end

  describe "worker fatal errors" do
    it "completes when a worker raises a non-StandardError exception" do
      supervisor = Fractor::Supervisor.new(
        worker_pools: [
          { worker_class: IntegrationTest::FatalErrorWorker, num_workers: 1 },
        ],
      )
      supervisor.add_work_item(IntegrationTest::MyWork.new(1))

      expect do
        Timeout.timeout(10) { supervisor.run }
      end.not_to raise_error

      expect(supervisor.results.errors.size).to eq(1)
      expect(supervisor.results.errors.first.error).to eq("fatal non-StandardError")
    end

    it "completes when a worker raises SystemExit" do
      supervisor = Fractor::Supervisor.new(
        worker_pools: [
          { worker_class: IntegrationTest::SystemExitWorker, num_workers: 1 },
        ],
      )
      supervisor.add_work_item(IntegrationTest::MyWork.new(1))

      expect do
        Timeout.timeout(10) { supervisor.run }
      end.not_to raise_error

      expect(supervisor.results.errors.size).to eq(1)
      expect(supervisor.results.errors.first.error).to eq("worker aborted")
    end

    it "continues processing remaining work after a fatal error" do
      supervisor = Fractor::Supervisor.new(
        worker_pools: [
          { worker_class: IntegrationTest::FatalOnOddWorker, num_workers: 1 },
        ],
      )
      supervisor.add_work_items((1..4).map { |i| IntegrationTest::MyWork.new(i) })

      expect do
        Timeout.timeout(10) { supervisor.run }
      end.not_to raise_error

      expect(supervisor.results.results.size).to eq(2)
      expect(supervisor.results.errors.size).to eq(2)
      expect(supervisor.results.results.map(&:result).sort).to eq([4, 8])
    end
  end
end
