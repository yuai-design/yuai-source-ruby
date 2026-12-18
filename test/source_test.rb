# frozen_string_literal: true

require "minitest/autorun"
require "yuai/source"

class YuaiSourceTest < Minitest::Test
  def collect_text(nodes)
    nodes.flat_map do |n|
      n["kind"] == "text" ? [n["text"]] : collect_text(n["children"] || [])
    end.join(" ")
  end

  def find_tag_id(nodes, tag)
    nodes.each do |n|
      return n["id"] if n["tag"] == tag

      found = find_tag_id(n["children"] || [], tag)
      return found if found
    end
    nil
  end

  def test_end_to_end_ruby_source_host_and_signing
    src = <<~YUAI
      use generic.*
      source Greeter {
        query greeting(name: String) : String
        command rename(next: String) : Result(String, String) invalidates [greeting]
      }

      component Main {
        signal greeting => Greeter.greeting(name: "Ruby")
        signal rename = Greeter.rename

        render {
          <Column>
            {when greeting {
              Ready(msg) => <Text>{msg}</Text>
            }}
            <Button onClick={rename(next: "Matz")}>"Rename"</Button>
          </Column>
        }
      }
    YUAI

    bundle = Yuai.compile(src)
    refute_empty bundle

    prefix = "Hello"
    greeter = Yuai::Source.new
      .query(:greeting) { |args| "#{prefix} #{args["name"]}" }
      .command(:rename) { |args| prefix = "Hi #{args["next"]}" }

    host = Yuai::Host.new(bundle, sources: { "Greeter" => greeter })
    begin
      tree = host.tree_snapshot
      assert_includes collect_text(tree["nodes"]), "Hello Ruby"

      btn_id = find_tag_id(tree["nodes"], "Button")
      refute_nil btn_id

      host.send_user_event(btn_id, :click)
      tree2 = host.tree_snapshot
      assert_includes collect_text(tree2["nodes"]), "Hi Matz Ruby"

      snap = host.snapshot
      refute_empty snap

      signed = Yuai.sign_snapshot(snap, "secret-key")
      verified = Yuai.verify_snapshot(signed, "secret-key")
      assert_equal snap, verified

      env = host.handoff("secret-key", "/assets/app.ybc", "/_yuai/bridge")
      assert_equal 1, env["version"]
      assert_equal "/assets/app.ybc", env["bundle_url"]
      assert_equal "/_yuai/bridge", env["bridge_url"]
      assert_equal "hydrate", env["mode"]
      decoded = Base64.strict_decode64(env["snapshot"])
      assert_equal snap, Yuai.verify_snapshot(decoded, "secret-key")

      bridge_res = host.handle_bridge_batch({
        "requests" => [
          { "op" => "subscribe", "demand_id" => "d-1", "source" => "Greeter", "query" => "greeting", "args" => { "name" => "Client" } },
          { "op" => "command", "command_id" => 7, "source" => "Greeter", "command" => "rename", "args" => { "next" => "Wire" } },
          { "op" => "refresh", "demand_id" => "d-1", "source" => "Greeter", "query" => "greeting", "args" => { "name" => "Client" } },
          { "op" => "unsubscribe", "demand_id" => "d-1" }
        ]
      })
      assert_equal [
        { "type" => "data_result", "demand_id" => "d-1", "ok" => true, "value" => "Hi Matz Client" },
        { "type" => "command_result", "command_id" => 7, "ok" => true, "value" => "Hi Wire" },
        { "type" => "data_result", "demand_id" => "d-1", "ok" => true, "value" => "Hi Wire Client" }
      ], bridge_res["responses"]
    ensure
      host.close
    end
  end
end
