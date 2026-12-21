# frozen_string_literal: true

require_relative "lib/fractor/version"

Gem::Specification.new do |spec|
  spec.name = "fractor"
  spec.version = Fractor::VERSION
  spec.authors = ["Ribose Inc."]
  spec.email = ["ronald.tse@ribose.com"]

  spec.summary = "Function-driven Ractors framework for Ruby"
  spec.description = "Fractor is a lightweight Ruby framework designed to simplify the process of distributing computational work across multiple Ractors."
  spec.homepage = "https://github.com/metanorma/fractor"
  spec.required_ruby_version = ">= 3.0.0"

  spec.metadata["allowed_push_host"] = "https://rubygems.org"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"

  # Specify which files should be added to the gem when it is released.
  # The `git ls-files -z` loads the files in the RubyGem that have been added into git.
  gemspec = File.basename(__FILE__)
  spec.files = IO.popen(%w[git ls-files -z], chdir: __dir__,
                                             err: IO::NULL) do |ls|
    ls.readlines("\x0", chomp: true).reject do |f|
      (f == gemspec) ||
        f.start_with?(*%w[bin/ test/ spec/ features/ .git .github appveyor
                          Gemfile])
    end
  end
  spec.bindir = "exe"
  spec.executables = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ["lib"]

  # Logger is part of Ruby standard library, but was removed from default gems in Ruby 4.0
  # Adding it as a dependency ensures compatibility with both Ruby 3.x and 4.x
  spec.add_dependency "logger"

  # Benchmark is part of Ruby standard library, but was removed from default gems in Ruby 4.0
  # Used in examples (log_analyzer)
  spec.add_dependency "benchmark"
end
