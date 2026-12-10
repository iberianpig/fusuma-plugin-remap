require_relative "../generated/touchpad"
require_relative "../generated/touch_keys"
require_relative "../lib/hid_poc"
require "yuuhi"

module TouchRelayPoc
  J = 0x0d
  K = 0x0e
  KEY_J = 36
  KEY_K = 37
  BTN_LEFT = 272
  FINGER = [
    0x05, 0x0d, 0x09, 0x22, 0xa1, 0x02, # Finger logical collection
    0x09, 0x42, 0x15, 0, 0x25, 1, 0x75, 1, 0x95, 1, 0x81, 2, # Tip switch
    0x75, 7, 0x95, 1, 0x81, 3,
    0x09, 0x51, 0x15, 0, 0x25, 127, 0x75, 8, 0x95, 1, 0x81, 2, # Contact ID
    0x05, 1, 0x09, 0x30, 0x09, 0x31, 0x15, 0, 0x26, 0xff, 0x03,
    0x75, 16, 0x95, 2, 0x81, 2, # X and Y
    0xc0
  ].pack("C*")
  TOUCHPAD = [0x05, 0x0d, 0x09, 5, 0xa1, 1].pack("C*") + FINGER + FINGER +
    [0x05, 0x0d, 0x09, 0x54, 0x15, 0, 0x25, 2, 0x75, 8, 0x95, 1, 0x81, 2, 0xc0].pack("C*")

  def self.touch_report(touching)
    [touching, 0, 50, 0, 60, 0, touching, 1, 90, 0, 100, 0, touching * 2].pack("C*")
  end

  def self.send_touch(pad, raw, report)
    pad.input(report)
    raise "touchpad HID report changed" unless HidPoc.raw_report(raw) == report
  rescue SystemCallError => error
    raise "touchpad hidraw: #{error.message}"
  end

  def self.relay(events, keyboard_map, expected)
    latency_us = -1
    count = events.poll(timeout_ms: 1000) do |bytes|
      time_ns, touching = bytes.unpack("Q<Q<")
      raise "unexpected touch edge #{touching}" unless bytes.bytesize == 16 && touching == expected
      keyboard_map[0] = touching
      latency_us = (Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond) - time_ns) / 1000
    end
    raise "expected one touch edge, got #{count}" unless count == 1 && latency_us >= 0
    puts "RELAY touch=#{expected} latency=#{latency_us} us (BPF edge to completed keyboard map update)"
  end

  def self.click(events, output, mouse_evdev, expected)
    count = events.poll(timeout_ms: 1000) do |bytes|
      button, pressed = bytes.unpack("L<L<")
      unless bytes.bytesize == 8 && button == 1 && pressed == expected
        raise "unexpected mouse edge #{[button, pressed].inspect}"
      end
      output.input([2, pressed].pack("CC"))
    end
    raise "expected one mouse edge, got #{count}" unless count == 1
    HidPoc.key_event(mouse_evdev, BTN_LEFT, expected)
  end

  def self.check(pad, pad_bpf, keyboard, keys_bpf, output, pad_raw, key_evdev, mouse_evdev)
    touch_on = touch_report(1)
    send_touch(pad, pad_raw, touch_on)
    relay(pad_bpf.maps.edges, keys_bpf.maps.touch_state, 1)
    send_touch(pad, pad_raw, touch_on)
    duplicates = pad_bpf.maps.edges.poll(timeout_ms: 20) { |_bytes| }
    raise "duplicate touch edge" unless duplicates == 0

    HidPoc.source_key(keyboard, J)
    click(keys_bpf.maps.mouse_edges, output, mouse_evdev, 1)

    touch_off = touch_report(0)
    send_touch(pad, pad_raw, touch_off)
    relay(pad_bpf.maps.edges, keys_bpf.maps.touch_state, 0)
    HidPoc.source_key(keyboard, 0)
    click(keys_bpf.maps.mouse_edges, output, mouse_evdev, 0)

    # A passthrough key would encounter any leaked J event first.
    HidPoc.source_key(keyboard, K)
    HidPoc.source_key(keyboard, 0)
    HidPoc.key_event(key_evdev, KEY_K, 1)
    HidPoc.key_event(key_evdev, KEY_K, 0)

    HidPoc.source_key(keyboard, J)
    HidPoc.source_key(keyboard, 0)
    HidPoc.key_event(key_evdev, KEY_J, 1)
    HidPoc.key_event(key_evdev, KEY_J, 0)
    puts "PASS touch on: J became BTN_LEFT; release stayed routed across touch off"
    puts "PASS touch off: J stayed J"
  end

  def self.with_devices(pad, keyboard, output)
    driver = File.basename(File.readlink("#{pad.sysfs_path}/driver"))
    puts "TOUCHPAD driver #{driver}"
    Touchpad.run(hid_id: pad.hid_id) do |pad_bpf|
      TouchKeys.open do |keys_bpf|
        keys_bpf.load!(hid_id: keyboard.hid_id)
        keys_bpf.maps.mouse_keys[J] = 1
        keys_bpf.attach!
        File.open(pad.hidraw_path, "rb") do |pad_raw|
          File.open(HidPoc.event_path(keyboard.sysfs_path, KEY_J), "rb") do |key_evdev|
            File.open(HidPoc.event_path(output.sysfs_path, BTN_LEFT), "rb") do |mouse_evdev|
              check(pad, pad_bpf, keyboard, keys_bpf, output, pad_raw, key_evdev, mouse_evdev)
            end
          end
        end
      end
    end
  end
end

begin
  Yuuhi::Device.open(name: "HID relay PoC touchpad", descriptor: TouchRelayPoc::TOUCHPAD, bus: 0x03) do |pad|
    Yuuhi::Device.open(name: "HID relay PoC keyboard", descriptor: HidPoc::SOURCE, bus: 0x03) do |keyboard|
      Yuuhi::Device.open(name: "HID relay PoC output", descriptor: HidPoc::OUTPUT) do |output|
        TouchRelayPoc.with_devices(pad, keyboard, output)
      end
    end
  end
  puts "PASS HID-BPF touch relay PoC"
rescue StandardError => error
  warn "FAIL HID-BPF touch relay PoC: #{error.message}"
  exit 1
end
