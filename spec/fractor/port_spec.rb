# frozen_string_literal: true

require "spec_helper"

RSpec.describe Fractor::Port do
  it "exposes the port interface on every Ruby version" do
    port = described_class.new

    expect(port).to respond_to(:<<)
    expect(port).to respond_to(:close)
    expect(port.closed?).to be false

    port.close
    expect(port.closed?).to be true
  end

  context "when Ruby 4.0+", :ruby4 do
    it "is a Ractor::Port" do
      expect(described_class.new).to be_a(Ractor::Port)
    end
  end

  context "when Ruby 3.x", :ruby3 do
    it "streams records through the worker Ractor channel" do
      port = described_class.new
      port_id = port.id

      ractor = Ractor.new(port) do |p|
        p << [:progress, 1]
        Ractor.yield(:done)
        :finished
      end

      ready, record_message = Ractor.select(ractor)
      expect(ready).to eq(ractor)
      expect(record_message).to eq({ type: :record, port_id: port_id,
                                     record: [:progress, 1] })

      _ready, value = Ractor.select(ractor)
      expect(value).to eq(:done)
    end

    it "raises Ractor::ClosedError after close" do
      port = described_class.new
      port.close

      expect { port << :record }.to raise_error(Ractor::ClosedError)
    end
  end
end
