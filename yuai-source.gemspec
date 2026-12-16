# frozen_string_literal: true

Gem::Specification.new do |spec|
  spec.name = "yuai-source"
  spec.version = "0.1.0"
  spec.authors = ["yuai-design"]
  spec.summary = "Ruby source host SDK for Yuai"
  spec.description = "Drive the Yuai bytecode VM from Ruby using stdlib Fiddle against libyuai."
  spec.homepage = "https://github.com/yuai-design/yuai-source-ruby"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2"
  spec.files = Dir["lib/**/*.rb", "README.md"]
  spec.require_paths = ["lib"]
end
