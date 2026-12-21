# frozen_string_literal: true

RSpec.describe Fractor::Work do
  describe "#initialize" do
    it "stores the input data" do
      input_data = "test data"
      work = described_class.new(input_data)

      expect(work.input).to eq(input_data)
    end

    it "works with various input types" do
      # Test with a number
      work1 = described_class.new(42)
      expect(work1.input).to eq(42)

      # Test with an array
      work2 = described_class.new([1, 2, 3])
      expect(work2.input).to eq([1, 2, 3])

      # Test with a hash
      work3 = described_class.new({ key: "value" })
      expect(work3.input).to eq({ key: "value" })

      # Test with nil
      work4 = described_class.new(nil)
      expect(work4.input).to be_nil
    end
  end

  describe "#to_s" do
    it "returns a string representation including the input" do
      work = described_class.new("test data")
      expect(work.to_s).to eq("Work: test data")
    end

    it "handles various input types for to_s" do
      # Test with a number
      work1 = described_class.new(42)
      expect(work1.to_s).to eq("Work: 42")

      # Test with an array
      work2 = described_class.new([1, 2, 3])
      expect(work2.to_s).to eq("Work: [1, 2, 3]")

      # Test with a hash
      work3 = described_class.new({ key: "value" })
      expect(work3.to_s).to include("Work:")
      expect(work3.to_s).to include("key")
      expect(work3.to_s).to include("value")
    end
  end

  describe "#id" do
    it "is assigned when the work item is created" do
      work = described_class.new("test data")

      expect(work.id).to eq(work.object_id)
    end

    it "is unique per work item" do
      work1 = described_class.new("data")
      work2 = described_class.new("data")

      expect(work1.id).not_to eq(work2.id)
    end

    it "is preserved when the work item is copied" do
      work = described_class.new("test data")
      copy = Marshal.load(Marshal.dump(work))

      expect(copy.object_id).not_to eq(work.object_id)
      expect(copy.id).to eq(work.id)
    end
  end

  describe "subclassing" do
    it "allows customization through subclassing" do
      # Define a test subclass
      class CustomWork < Fractor::Work
        def initialize(primary_data, extra_data = nil)
          super({ primary_data: primary_data, extra_data: extra_data })
        end

        def primary_data
          input[:primary_data]
        end

        def extra_data
          input[:extra_data]
        end

        def to_s
          "CustomWork: #{primary_data} (#{extra_data})"
        end
      end

      # Create a custom work instance
      custom_work = CustomWork.new("primary data", "extra info")

      # Verify inheritance
      expect(custom_work).to be_a(described_class)
      expect(custom_work.primary_data).to eq("primary data")
      expect(custom_work.extra_data).to eq("extra info")
      expect(custom_work.to_s).to eq("CustomWork: primary data (extra info)")
    end
  end
end
