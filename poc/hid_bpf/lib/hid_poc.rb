module HidPoc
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

  def self.raw_report(io)
    raise "timed out waiting for hidraw report" unless IO.select([io], nil, nil, 3)
    io.sysread(64)
  end

  def self.event_path(sysfs_path, keycode)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
    word_index = -(keycode / 64 + 1)
    digit_index = -(keycode % 64 / 4 + 1)
    mask = 1 << (keycode % 4)
    loop do
      Dir.glob("#{sysfs_path}/input/input*/event*").each do |entry|
        word = File.read("#{File.dirname(entry)}/capabilities/key").split[word_index]
        next if !word || word.size < -digit_index || (word[digit_index, 1].to_i(16) & mask) == 0
        path = "/dev/input/#{File.basename(entry)}"
        return path if File.exist?(path)
      end
      raise "no evdev node with key #{keycode} for #{sysfs_path}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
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
end
