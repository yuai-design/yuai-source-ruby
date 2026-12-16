# yuai-source-ruby

Ruby source host SDK for [Yuai](https://github.com/yuai-design/yuai), using Ruby's built-in `Fiddle` FFI against `libyuai` with zero external gem dependencies.

## Usage

```ruby
require "yuai/source"

bundle = Yuai.compile(File.read("app.yuai"))
greeter = Yuai::Source.new
  .query(:greeting) { |args| "Hello #{args["name"]}" }
  .command(:rename) { |args| "Hi #{args["next"]}" }

host = Yuai::Host.new(bundle, sources: { "Greeter" => greeter })
tree = host.tree_snapshot
host.close
```

## Testing

```bash
ruby -Ilib test/source_test.rb
```
