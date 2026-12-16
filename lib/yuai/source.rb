# frozen_string_literal: true

require "base64"
require "fiddle"
require "fiddle/import"
require "json"

module Yuai
  class Error < StandardError; end

  module Native
    extend Fiddle::Importer

    def self.find_library
      candidates = []
      if ENV["YUAI_LIB_PATH"] && !ENV["YUAI_LIB_PATH"].empty?
        candidates << ENV["YUAI_LIB_PATH"]
      end
      ext = RbConfig::CONFIG["host_os"] =~ /darwin/ ? "dylib" : "so"
      candidates << File.expand_path("../../../yuai/target/release/libyuai.#{ext}", __dir__)
      candidates << File.expand_path("../../../yuai/target/debug/libyuai.#{ext}", __dir__)
      candidates << "libyuai.#{ext}"
      candidates.find { |p| p.include?("/") ? File.exist?(p) : true } || "libyuai.#{ext}"
    end

    dlload find_library

    extern "unsigned char* yuai_compile(const unsigned char*, size_t, size_t*)"
    extern "void* yuai_vm_init_with_target(const unsigned char*, size_t, const char*, const char*, char**)"
    extern "void* yuai_vm_restore(const unsigned char*, size_t, const unsigned char*, size_t)"
    extern "char* yuai_vm_dispatch(void*, const char*)"
    extern "char* yuai_vm_set_target(void*, const char*)"
    extern "char* yuai_vm_tree_json(const void*)"
    extern "unsigned char* yuai_vm_snapshot(const void*, size_t*)"
    extern "void yuai_vm_free(void*)"
    extern "unsigned char* yuai_snapshot_sign(const unsigned char*, size_t, const unsigned char*, size_t, size_t*)"
    extern "unsigned char* yuai_snapshot_verify(const unsigned char*, size_t, const unsigned char*, size_t, size_t*)"
    extern "void yuai_string_free(char*)"
    extern "void yuai_bytes_free(unsigned char*, size_t)"
  end

  def self.default_web_target
    {
      "port" => "web",
      "form" => "desktop",
      "scheme" => "light",
      "width" => 1280,
      "capabilities" => %w[hover pointer rich_layout]
    }
  end

  def self.compile(source)
    raw = source.to_s.b
    raise Error, "empty source" if raw.empty?

    out_len_buf = [0].pack("Q")
    ptr = Native.yuai_compile(raw, raw.bytesize, out_len_buf)
    raise Error, "failed to compile yuai source" if ptr.null?

    out_len = out_len_buf.unpack1("Q")
    bytes = ptr[0, out_len].b
    Native.yuai_bytes_free(ptr, out_len)
    bytes
  end

  def self.sign_snapshot(snapshot, secret)
    snap = snapshot.b
    sec = secret.b
    raise Error, "snapshot and secret must be non-empty" if snap.empty? || sec.empty?

    out_len_buf = [0].pack("Q")
    ptr = Native.yuai_snapshot_sign(snap, snap.bytesize, sec, sec.bytesize, out_len_buf)
    raise Error, "failed to sign snapshot" if ptr.null?

    out_len = out_len_buf.unpack1("Q")
    bytes = ptr[0, out_len].b
    Native.yuai_bytes_free(ptr, out_len)
    bytes
  end

  def self.verify_snapshot(signed, secret)
    sig = signed.b
    sec = secret.b
    raise Error, "signed snapshot and secret must be non-empty" if sig.empty? || sec.empty?

    out_len_buf = [0].pack("Q")
    ptr = Native.yuai_snapshot_verify(sig, sig.bytesize, sec, sec.bytesize, out_len_buf)
    raise Error, "invalid or forged snapshot signature" if ptr.null?

    out_len = out_len_buf.unpack1("Q")
    bytes = ptr[0, out_len].b
    Native.yuai_bytes_free(ptr, out_len)
    bytes
  end

  class Source
    attr_reader :queries, :streams, :commands

    def initialize
      @queries = {}
      @streams = {}
      @commands = {}
    end

    def query(name, &block)
      @queries[name.to_s] = block
      self
    end

    def stream(name, &block)
      @streams[name.to_s] = block
      self
    end

    def command(name, &block)
      @commands[name.to_s] = block
      self
    end
  end

  class Host
    def initialize(bundle, route: { "path" => "/", "params" => {} }, target: Yuai.default_web_target, sources: {})
      raw_bundle = bundle.b
      raise Error, "empty bundle" if raw_bundle.empty?

      @sources = sources.transform_keys(&:to_s)
      route_json = JSON.generate(route)
      target_json = JSON.generate(target)
      out_batch_ptr = Fiddle::Pointer.malloc(Fiddle::SIZEOF_VOIDP, Fiddle::RUBY_FREE)
      out_batch_ptr[0, Fiddle::SIZEOF_VOIDP] = [0].pack("Q")

      @vm = Native.yuai_vm_init_with_target(raw_bundle, raw_bundle.bytesize, route_json, target_json, out_batch_ptr)
      raise Error, "failed to initialize Yuai VM" if @vm.null?

      batch_cptr = Fiddle::Pointer.new(out_batch_ptr[0, Fiddle::SIZEOF_VOIDP].unpack1("Q"))
      unless batch_cptr.null?
        batch_json = batch_cptr.to_s
        Native.yuai_string_free(batch_cptr)
        resolve_batch(batch_json)
      end
    end

    def close
      return if @vm.nil? || @vm.null?

      Native.yuai_vm_free(@vm)
      @vm = nil
    end

    def send_user_event(node_id, event, payload = nil)
      dispatch_map({ "type" => "user_event", "node_id" => node_id, "event" => event.to_s, "payload" => payload })
    end

    def send_host_event(listener_id, payload = nil)
      dispatch_map({ "type" => "host_event", "listener_id" => listener_id.to_s, "payload" => payload })
    end

    def set_target(target)
      raise Error, "host closed" if @vm.nil?

      ptr = Native.yuai_vm_set_target(@vm, JSON.generate(target))
      return if ptr.null?

      batch = ptr.to_s
      Native.yuai_string_free(ptr)
      resolve_batch(batch)
    end

    def tree_snapshot
      raise Error, "host closed" if @vm.nil?

      ptr = Native.yuai_vm_tree_json(@vm)
      raise Error, "failed to read tree_json" if ptr.null?

      raw = ptr.to_s
      Native.yuai_string_free(ptr)
      JSON.parse(raw)
    end

    def snapshot
      raise Error, "host closed" if @vm.nil?

      out_len_buf = [0].pack("Q")
      ptr = Native.yuai_vm_snapshot(@vm, out_len_buf)
      raise Error, "failed to create snapshot" if ptr.null?

      out_len = out_len_buf.unpack1("Q")
      bytes = ptr[0, out_len].b
      Native.yuai_bytes_free(ptr, out_len)
      bytes
    end

    def handoff(secret, bundle_url, bridge_url, mode = "hydrate")
      snap = snapshot
      signed = Yuai.sign_snapshot(snap, secret)
      {
        "version" => 1,
        "bundle_url" => bundle_url,
        "snapshot" => Base64.strict_encode64(signed),
        "bridge_url" => bridge_url,
        "mode" => mode || "hydrate"
      }
    end

    def handle_bridge_batch(requests_or_envelope)
      requests =
        if requests_or_envelope.is_a?(Array)
          requests_or_envelope
        elsif requests_or_envelope.is_a?(Hash)
          requests_or_envelope["requests"] || requests_or_envelope[:requests] || []
        else
          []
        end

      responses = []
      requests.each do |req|
        op = (req["op"] || req[:op]).to_s
        case op
        when "subscribe", "refresh"
          source_name = (req["source"] || req[:source]).to_s
          query_name = (req["query"] || req[:query]).to_s
          demand_id = req["demand_id"] || req[:demand_id]
          kind = (req["kind"] || req[:kind]).to_s
          args = req["args"] || req[:args] || {}
          src = @sources[source_name]
          fn =
            if src.nil?
              nil
            elsif kind == "stream"
              src.streams[query_name] || src.queries[query_name]
            else
              src.queries[query_name] || src.streams[query_name]
            end
          if fn
            begin
              val = fn.call(args)
              ok = true
            rescue StandardError => e
              val = e.message
              ok = false
            end
          else
            val = "Unbound query #{source_name}.#{query_name}"
            ok = false
          end
          responses << {
            "type" => "data_result",
            "demand_id" => demand_id,
            "ok" => ok,
            "value" => val
          }
        when "command"
          source_name = (req["source"] || req[:source]).to_s
          command_name = (req["command"] || req[:command]).to_s
          command_id = req["command_id"] || req[:command_id]
          args = req["args"] || req[:args] || {}
          src = @sources[source_name]
          fn = src&.commands&.[](command_name)
          if fn
            begin
              val = fn.call(args)
              ok = true
            rescue StandardError => e
              val = e.message
              ok = false
            end
          else
            val = "Unbound command #{source_name}.#{command_name}"
            ok = false
          end
          responses << {
            "type" => "command_result",
            "command_id" => command_id,
            "ok" => ok,
            "value" => val
          }
        end
      end

      { "responses" => responses }
    end

    private

    def dispatch_raw(json_str)
      ptr = Native.yuai_vm_dispatch(@vm, json_str)
      return "" if ptr.null?

      res = ptr.to_s
      Native.yuai_string_free(ptr)
      res
    end

    def dispatch_map(map)
      raise Error, "host closed" if @vm.nil?

      batch = dispatch_raw(JSON.generate(map))
      resolve_batch(batch) unless batch.empty?
    end

    def resolve_batch(initial_json)
      current = initial_json
      8.times do
        batch = JSON.parse(current)
        next_json = ""

        (batch["commands"] || []).each do |cmd|
          src = @sources[cmd["source"]]
          fn = src&.commands&.[](cmd["command"])
          if fn
            begin
              val = fn.call(cmd["args"] || {})
              ok = true
            rescue StandardError => e
              val = e.message
              ok = false
            end
          else
            val = "Unbound command #{cmd["source"]}.#{cmd["command"]}"
            ok = false
          end
          next_json = dispatch_raw(JSON.generate({
            "type" => "command_result",
            "command_id" => cmd["command_id"],
            "ok" => ok,
            "value" => val
          }))
        end

        (batch["demands"] || []).each do |d|
          next unless %w[subscribe refresh].include?(d["op"])

          src = @sources[d["source"]]
          next unless src

          fn = d["kind"] == "stream" ? (src.streams[d["query"]] || src.queries[d["query"]]) : src.queries[d["query"]]
          next unless fn

          begin
            val = fn.call(d["args"] || {})
            ok = true
          rescue StandardError => e
            val = e.message
            ok = false
          end
          next_json = dispatch_raw(JSON.generate({
            "type" => "data_result",
            "demand_id" => d["demand_id"],
            "ok" => ok,
            "value" => val
          }))
        end

        break if next_json.empty?

        current = next_json
      end
    rescue JSON::ParserError
      nil
    end
  end
end
