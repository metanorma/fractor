# frozen_string_literal: true

require "spec_helper"
require "stringio"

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
    output = StringIO.new
    original_stderr = $stderr
    $stderr = output

    described_class.warn("warning message", ractor_name: "worker-1")

    expect(output.string).to include("[WARN ]")
    expect(output.string).to include("[worker-1] warning message")
  ensure
    $stderr = original_stderr
  end

  it "writes an exception backtrace to stderr" do
    described_class.debug!
    output = StringIO.new
    original_stderr = $stderr
    $stderr = output
    error = RuntimeError.new("boom").tap { |e| e.set_backtrace(["specline:1"]) }

    described_class.error("failed", ractor_name: "worker-1", exception: error)

    expect(output.string).to include("RuntimeError: boom")
    expect(output.string).to include("specline:1")
  ensure
    $stderr = original_stderr
  end
end
