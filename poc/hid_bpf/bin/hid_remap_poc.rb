require_relative "../generated/remap"
require_relative "../lib/hid_poc"
require "yuuhi"

module HidRemapPoc
  A = 0x04
  D = 0x07
  H = 0x0b
  I = 0x0c
  F1 = 0x3a

  KEY_B = 48
  KEY_C = 46
  KEY_D = 32
  KEY_H = 35
  KEY_I = 23

  class KeyboardOutput
    def initialize(device)
      @device = device
      @held = []
    end

    def edge(usage, pressed)
      if pressed == 1
        @held << usage
      else
        index = @held.index(usage)
        raise "output release without press for usage #{usage}" if index.nil?
        @held.delete_at(index)
      end
      report = [1, 0, 0] + @held.uniq
      raise "output exceeds the six-key report" if report.size > 9
      report << 0 while report.size < 9
      @device.input(report.pack("C*"))
    end
  end

  def self.replay(output, edge)
    id, usage, pressed = edge
    if id == 0
      output.edge(usage, pressed)
    elsif pressed == 1
      output.edge(H, 1)
      output.edge(H, 0)
      output.edge(I, 1)
      output.edge(I, 0)
    end
  end

  def self.play_macro(bpf, output, ordered)
    events = bpf.maps.events
    completed = bpf.maps.completed
    expected = [[1, F1, 1], [1, F1, 0]]
    expected << [0, D, 1] if ordered
    seen = 0
    while seen < expected.size
      count = events.poll(timeout_ms: 1000) do |bytes|
        id, sequence, usage, pressed = bytes.unpack("Q<Q<L<L<")
        edge = [id, usage, pressed]
        unless bytes.bytesize == 24 && expected[seen] == edge
          raise "unexpected macro or deferred edge #{edge.inspect}"
        end
        replay(output, edge)
        completed[0] = sequence
        seen += 1
      end
      raise "timed out waiting for macro or deferred edge #{seen}" if count == 0
    end
  end

  def self.release_deferred(bpf, output)
    count = bpf.maps.events.poll(timeout_ms: 1000) do |bytes|
      id, sequence, usage, pressed = bytes.unpack("Q<Q<L<L<")
      edge = [id, usage, pressed]
      unless bytes.bytesize == 24 && edge == [0, D, 0]
        raise "unexpected deferred release"
      end
      replay(output, edge)
      bpf.maps.completed[0] = sequence
    end
    raise "expected one deferred release, got #{count}" unless count == 1
  end

  def self.measure(source, output, source_events, output_events, bpf, ordered)
    bpf.maps.preserve_order[0] = ordered ? 1 : 0
    HidPoc.source_key(source, F1)
    HidPoc.source_key(source, F1)
    HidPoc.source_key(source, 0)
    sent_d = Process.clock_gettime(Process::CLOCK_REALTIME, :microsecond)
    HidPoc.source_key(source, D)
    raise "macro did not set pending" if ordered && bpf.maps.pending[0] == bpf.maps.completed[0]
    play_macro(bpf, output, ordered)
    raise "queued edges remain pending" unless bpf.maps.pending[0] == bpf.maps.completed[0]
    HidPoc.source_key(source, 0)
    release_deferred(bpf, output) if ordered

    h_press = HidPoc.key_event(output_events, KEY_H, 1)
    HidPoc.key_event(output_events, KEY_H, 0)
    HidPoc.key_event(output_events, KEY_I, 1)
    i_release = HidPoc.key_event(output_events, KEY_I, 0)
    d_events = ordered ? output_events : source_events
    d_press = HidPoc.key_event(d_events, KEY_D, 1)
    HidPoc.key_event(d_events, KEY_D, 0)
    # A subsequent legitimate source event exposes a leaked F1 or deferred D.
    HidPoc.source_key(source, A)
    HidPoc.source_key(source, 0)
    HidPoc.key_event(source_events, KEY_C, 1)
    HidPoc.key_event(source_events, KEY_C, 0)

    raise "deferred D arrived before macro ended" if ordered && d_press < i_release
    mode = ordered ? "pending" : "baseline"
    puts "ORDER #{mode} (D minus H press: #{d_press - h_press} us, D minus I release: #{d_press - i_release} us)"
    latency = d_press - sent_d
    puts "LATENCY #{mode} D send to evdev: #{latency} us"
    latency
  end

  def self.check(source, output, source_events, output_events)
    Remap.open do |bpf|
      bpf.load!(hid_id: source.hid_id)
      bpf.maps.layers[A] = 0x05
      bpf.maps.layers[(1 << 16) | A] = 0x06
      bpf.maps.macros[F1] = 1
      bpf.attach!

      [KEY_B, KEY_C].each_with_index do |code, layer|
        bpf.maps.active_layer[0] = layer
        HidPoc.source_key(source, A)
        HidPoc.source_key(source, 0)
        HidPoc.key_event(source_events, code, 1)
        HidPoc.key_event(source_events, code, 0)
        puts "PASS layer #{layer}: A produced evdev key #{code}"
      end

      keyboard_output = KeyboardOutput.new(output)
      baseline = measure(source, keyboard_output, source_events, output_events, bpf, false)
      ordered = measure(source, keyboard_output, source_events, output_events, bpf, true)
      puts "LATENCY added for D: #{ordered - baseline} us"
      puts "PASS F1 suppressed; H/I completed before deferred D"
    end
  end
end

begin
  Yuuhi::Device.open(name: "HID remap PoC source", descriptor: HidPoc::SOURCE, bus: 0x03) do |source|
    Yuuhi::Device.open(name: "HID remap PoC output", descriptor: HidPoc::OUTPUT) do |output|
      File.open(HidPoc.event_path(source.sysfs_path, HidRemapPoc::KEY_H), "rb") do |source_events|
        File.open(HidPoc.event_path(output.sysfs_path, HidRemapPoc::KEY_H), "rb") do |output_events|
          HidRemapPoc.check(source, output, source_events, output_events)
        end
      end
    end
  end
  puts "PASS HID-BPF remap PoC"
rescue StandardError => error
  warn "FAIL HID-BPF remap PoC: #{error.message}"
  exit 1
end
