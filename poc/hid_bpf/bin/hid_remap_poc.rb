require_relative "../generated/remap"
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

  KEYBOARD_HEADER = [0x05, 0x01, 0x09, 0x06, 0xa1, 0x01].pack("C*")
  KEYBOARD_FIELDS = [
    0x05, 0x07, 0x19, 0xe0, 0x29, 0xe7, 0x15, 0x00, 0x25, 0x01,
    0x75, 0x01, 0x95, 0x08, 0x81, 0x02, # Modifier bits
    0x75, 0x08, 0x95, 0x01, 0x81, 0x01, # Reserved byte
    0x19, 0x00, 0x29, 0x65, 0x15, 0x00, 0x25, 0x65,
    0x75, 0x08, 0x95, 0x06, 0x81, 0x00, # Six key usages
    0xc0
  ].pack("C*")
  MOUSE = [
    0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x85, 0x02, # Report ID 2
    0x09, 0x01, 0xa1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x15, 0x00, 0x25, 0x01,
    0x75, 0x01, 0x95, 0x03, 0x81, 0x02, # Three mouse buttons
    0x75, 0x05, 0x95, 0x01, 0x81, 0x01, # Padding
    0xc0, 0xc0
  ].pack("C*")
  SOURCE = KEYBOARD_HEADER + KEYBOARD_FIELDS
  OUTPUT = KEYBOARD_HEADER + [0x85, 0x01].pack("C*") + KEYBOARD_FIELDS + MOUSE

  def self.keyboard_event_path(sysfs_path)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
    loop do
      Dir.glob("#{sysfs_path}/input/input*/event*").each do |entry|
        bits = File.read("#{File.dirname(entry)}/capabilities/key").split.last
        # A keyboard supports KEY_H, bit 35 in the bitmap.
        next if !bits || bits.size < 9 || (bits[-9, 1].to_i(16) & 8) == 0
        path = "/dev/input/#{File.basename(entry)}"
        return path if File.exist?(path)
      end
      raise "no keyboard evdev node for #{sysfs_path}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      sleep 0.01
    end
  end

  def self.key_event(io, expected_code, expected_value)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
    loop do
      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise "timed out waiting for evdev key #{expected_code}" if remaining <= 0 || !IO.select([io], nil, nil, remaining)
      # Linux input_event on 64-bit little-endian systems.
      seconds, micros, type, code, value = io.sysread(24).unpack("q<q<S<S<l<")
      raise "evdev dropped events" if type == 0 && code == 3
      next unless type == 1
      unless code == expected_code && value == expected_value
        raise "expected evdev key #{expected_code}/#{expected_value}, got #{code}/#{value}"
      end
      return seconds * 1_000_000 + micros
    end
  end

  def self.source_key(device, usage)
    device.input([0, 0, usage, 0, 0, 0, 0, 0].pack("C*"))
  end

  def self.tap_output(device, usage)
    device.input([1, 0, 0, usage, 0, 0, 0, 0, 0].pack("C*"))
    device.input([1, 0, 0, 0, 0, 0, 0, 0, 0].pack("C*"))
  end

  def self.play_macro(events, output)
    edge = 1
    while edge >= 0
      count = events.poll(timeout_ms: 1000) do |bytes|
        id, usage, pressed = bytes.unpack("Q<L<L<")
        unless bytes.bytesize == 16 && id == 1 && usage == F1 && pressed == edge
          raise "unexpected macro record #{[id, usage, pressed].inspect}"
        end
        if pressed == 1
          tap_output(output, H)
          tap_output(output, I)
        end
        edge -= 1
      end
      raise "timed out waiting for macro edge #{edge}" if count == 0
    end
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
        source_key(source, A)
        source_key(source, 0)
        key_event(source_events, code, 1)
        key_event(source_events, code, 0)
        puts "PASS layer #{layer}: A produced evdev key #{code}"
      end

      source_key(source, F1)
      source_key(source, F1)
      source_key(source, 0)
      source_key(source, D)
      source_key(source, 0)
      play_macro(bpf.maps.events, output)

      h_press = key_event(output_events, KEY_H, 1)
      key_event(output_events, KEY_H, 0)
      key_event(output_events, KEY_I, 1)
      i_release = key_event(output_events, KEY_I, 0)
      # Reading the subsequent D transition also checks for a leaked F1 transition.
      d_press = key_event(source_events, KEY_D, 1)
      key_event(source_events, KEY_D, 0)
      puts "PASS F1 suppressed; macro emitted H and I press/release"

      order = if d_press < h_press
        "D before macro"
      elsif d_press > i_release
        "D after macro"
      elsif d_press == h_press || d_press == i_release
        "timestamp tie at macro boundary"
      else
        "D during macro"
      end
      puts "ORDER #{order} (D minus H press: #{d_press - h_press} us, D minus I release: #{d_press - i_release} us)"
    end
  end
end

begin
  Yuuhi::Device.open(name: "HID remap PoC source", descriptor: HidRemapPoc::SOURCE, bus: 0x03) do |source|
    Yuuhi::Device.open(name: "HID remap PoC output", descriptor: HidRemapPoc::OUTPUT) do |output|
      File.open(HidRemapPoc.keyboard_event_path(source.sysfs_path), "rb") do |source_events|
        File.open(HidRemapPoc.keyboard_event_path(output.sysfs_path), "rb") do |output_events|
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
