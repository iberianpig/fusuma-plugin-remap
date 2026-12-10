require_relative "../generated/hhkb_drift"
require_relative "../lib/hid_poc"
require "yuuhi"

module HhkbDriftPoc
  MOUSE_HEADER = [0x05, 0x01, 0x09, 0x02, 0xa1, 0x01].pack("C*")
  MOUSE_FIELDS = [
    0x09, 0x01, 0xa1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x08, 0x15, 0x00, 0x25, 0x01,
    0x75, 0x01, 0x95, 0x08, 0x81, 0x02, # Eight button bits
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x38,
    0x15, 0x80, 0x25, 0x7f, 0x75, 0x08, 0x95, 0x03, 0x81, 0x06, # X, Y, wheel
    0x05, 0x0c, 0x0a, 0x38, 0x02, 0x95, 0x01, 0x81, 0x06, # AC Pan
    0xc0, 0xc0
  ].pack("C*")
  USB = MOUSE_HEADER + MOUSE_FIELDS
  BLUETOOTH = MOUSE_HEADER + [0x85, 1].pack("C*") + MOUSE_FIELDS +
    HidPoc::KEYBOARD_HEADER + [0x85, 127].pack("C*") + HidPoc::KEYBOARD_FIELDS

  def self.expect(device, raw, prefix, input, expected)
    device.input(prefix + input.pack("Ccccc"))
    actual = HidPoc.raw_report(raw)
    raise "unexpected mouse report #{actual.bytes.inspect}" unless actual == prefix + expected.pack("Ccccc")
    actual
  end

  def self.check(bus, report_id, descriptor)
    Yuuhi::Device.open(name: "HHKB-Studio", descriptor: descriptor, bus: bus) do |device|
      HhkbDrift.open do |bpf|
        bpf.rodata.deadzone = 1
        bpf.rodata.report_id = report_id
        bpf.load!(hid_id: device.hid_id)
        bpf.attach!
        File.open(device.hidraw_path, "rb") do |raw|
          prefix = report_id == 0 ? "" : [report_id].pack("C")
          zero = [0, 0, 0, 0, 0]
          actual = expect(device, raw, prefix, [0, 1, -1, 0, 0], zero)
          expect(device, raw, prefix, [0, -1, 1, 0, 0], zero)
          move = [0, 40, -20, 0, 0]
          expect(device, raw, prefix, move, move)
          click = [1, 1, -1, 0, 0]
          expect(device, raw, prefix, click, click)
          expect(device, raw, prefix, [0, -1, 1, 2, -3], [0, 0, 0, 2, -3])
          if report_id == 1
            keyboard = [127, 0, 0, 4, 0, 0, 0, 0, 0].pack("C*")
            device.input(keyboard)
            raise "Bluetooth keyboard report changed" unless HidPoc.raw_report(raw) == keyboard
            device.input([127, 0, 0, 0, 0, 0, 0, 0, 0].pack("C*"))
          end
          puts "PASS bus #{bus}: drift zeroed; real movement, button and scroll preserved"
          puts "HIDRAW bus #{bus}: idle report still delivered #{actual.bytes.inspect}"
        end
      end
    end
  end
end

begin
  HhkbDriftPoc.check(0x03, 0, HhkbDriftPoc::USB)
  HhkbDriftPoc.check(0x05, 1, HhkbDriftPoc::BLUETOOTH)
  puts "PASS HHKB drift PoC"
rescue StandardError => error
  warn "FAIL HHKB drift PoC: #{error.message}"
  exit 1
end
