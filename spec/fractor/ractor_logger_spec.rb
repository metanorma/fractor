# frozen_string_literal: true

require "spec_helper"

RSpec.describe Fractor::RactorLogger do
  around do |example|
    original_enabled = described_class.enabled
    original_level = described_class.level
    example.run
  ensure
    described_class.enabled = original_enabled
    described_class.level = original_level
  end

  it "logs a warning without recursing when debug logging is enabled" do
    described_class.debug!

    expect { described_class.warn("warning message") }.not_to raise_error
  end

  it "writes the warning to stderr" do
    described_class.debug!

    expect do
      described_class.warn("warning message", ractor_name: "worker-1")
    end.to output(/\[WARN \] \[worker-1\] warning message/).to_stderr
  end

  it "writes an exception backtrace to stderr" do
    described_class.debug!
    error = RuntimeError.new("boom").tap { |e| e.set_backtrace(["specline:1"]) }

    expect do
      described_class.error("failed", ractor_name: "worker-1", exception: error)
    end.to output(/RuntimeError: boom.*specline:1/m).to_stderr
  end
end
