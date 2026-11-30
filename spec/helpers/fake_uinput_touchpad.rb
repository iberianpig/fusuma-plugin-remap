# frozen_string_literal: true

module Fusuma
  module Plugin
    module Remap
      # A virtual multitouch touchpad created through /dev/uinput, for the E2E
      # specs. It reports finger counts with BTN_TOUCH / BTN_TOOL_* as a real
      # touchpad without pressure does, so libinput classifies it as a
      # touchpad and turns its touches into pointer events.
      #
      # Adapted from fusuma's spec/helpers/uinput_helper.rb (fusuma#362).
      class FakeUinputTouchpad
        EV_SYN = 0x00
        EV_KEY = 0x01
        EV_ABS = 0x03
        SYN_REPORT = 0x00

        BTN_TOUCH = 0x14a
        BTN_TOOL_FINGER = 0x145
        BTN_TOOL_DOUBLETAP = 0x14d
        BTN_TOOL_TRIPLETAP = 0x14e
        BTN_TOOL_QUADTAP = 0x14f
        TOOL_BUTTONS = {
          1 => BTN_TOOL_FINGER,
          2 => BTN_TOOL_DOUBLETAP,
          3 => BTN_TOOL_TRIPLETAP,
          4 => BTN_TOOL_QUADTAP
        }.freeze

        ABS_X = 0x00
        ABS_Y = 0x01
        ABS_MT_SLOT = 0x2f
        ABS_MT_POSITION_X = 0x35
        ABS_MT_POSITION_Y = 0x36
        ABS_MT_TRACKING_ID = 0x39

        INPUT_PROP_POINTER = 0x00

        UI_SET_EVBIT = 0x40045564
        UI_SET_KEYBIT = 0x40045565
        UI_SET_ABSBIT = 0x40045567
        UI_SET_PROPBIT = 0x4004556e
        UI_DEV_SETUP = 0x405c5503
        UI_ABS_SETUP = 0x401c5504
        UI_DEV_CREATE = 0x5501
        UI_DEV_DESTROY = 0x5502

        # struct input_event on 64-bit Linux: time (2 x long), type, code, value
        INPUT_EVENT_FORMAT = "qqSSl"
        # struct uinput_setup: input_id (4 x u16), name[80], ff_effects_max
        UINPUT_SETUP_FORMAT = "SSSS a80 L"
        # struct uinput_abs_setup: code (u16), padding, input_absinfo
        # (value, minimum, maximum, fuzz, flat, resolution; 6 x s32)
        UINPUT_ABS_SETUP_FORMAT = "S x2 llllll"

        MAX_X = 3000
        MAX_Y = 2000
        RESOLUTION = 10 # units per mm, so the pad is 300 x 200 mm

        attr_reader :name, :path

        # @param name [String] device name, also what DeviceSelector matches
        # @param slots [Integer] number of multitouch slots
        def initialize(name:, slots: 5, product: 0x5678)
          @name = name
          @slots = slots
          @product = product
          @io = File.open("/dev/uinput", File::WRONLY | File::NONBLOCK)
          @active_slots = {}
          @key_state = Hash.new(0)
          setup_device
          @path = self.class.wait_for_event_paths(name, count: 1).first
        end

        # Event nodes whose device has the given name, once udev has made
        # them readable. Event numbers are reused, so match on the name.
        def self.event_paths(name)
          Dir.glob("/sys/class/input/event*/device/name").filter_map do |name_file|
            next unless File.read(name_file).strip == name

            path = "/dev/input/#{name_file[/event\d+/]}"
            path if File.readable?(path)
          end.sort
        end

        def self.wait_for_event_paths(name, count:, timeout: 10)
          deadline = Time.now + timeout
          loop do
            paths = event_paths(name)
            return paths if paths.size == count
            raise "expected #{count} event node(s) named #{name}, found #{paths.size}" if Time.now > deadline

            sleep 0.05
          end
        end

        # Put one finger down, move it in small steps at about 100 Hz, and
        # lift it. libinput drops motion that arrives in bursts (touch jump
        # detection), so the frames are paced.
        def swipe(from:, by:, steps: 30, interval: 0.01, slot: 0)
          x, y = from
          dx, dy = by
          touch_down(slot, x, y)
          sleep interval
          steps.times do |i|
            touch_move(slot, x + dx * (i + 1) / steps, y + dy * (i + 1) / steps)
            sleep interval
          end
          touch_up(slot)
        end

        def touch_down(slot, x, y)
          write_event(EV_ABS, ABS_MT_SLOT, slot)
          write_event(EV_ABS, ABS_MT_TRACKING_ID, slot + 1 + rand(1000) * 10)
          write_event(EV_ABS, ABS_MT_POSITION_X, x)
          write_event(EV_ABS, ABS_MT_POSITION_Y, y)
          @active_slots[slot] = true
          update_tool_buttons
          write_event(EV_ABS, ABS_X, x)
          write_event(EV_ABS, ABS_Y, y)
          syn_report
        end

        def touch_move(slot, x, y)
          write_event(EV_ABS, ABS_MT_SLOT, slot)
          write_event(EV_ABS, ABS_MT_POSITION_X, x)
          write_event(EV_ABS, ABS_MT_POSITION_Y, y)
          write_event(EV_ABS, ABS_X, x)
          write_event(EV_ABS, ABS_Y, y)
          syn_report
        end

        def touch_up(slot)
          write_event(EV_ABS, ABS_MT_SLOT, slot)
          write_event(EV_ABS, ABS_MT_TRACKING_ID, -1)
          @active_slots.delete(slot)
          update_tool_buttons
          syn_report
        end

        def destroy
          return if @io.closed?

          @io.ioctl(UI_DEV_DESTROY, 0)
          @io.close
        end

        private

        def setup_device
          [EV_SYN, EV_KEY, EV_ABS].each { |type| @io.ioctl(UI_SET_EVBIT, type) }
          [BTN_TOUCH, *TOOL_BUTTONS.values].each { |code| @io.ioctl(UI_SET_KEYBIT, code) }
          [ABS_X, ABS_Y, ABS_MT_SLOT, ABS_MT_TRACKING_ID, ABS_MT_POSITION_X, ABS_MT_POSITION_Y].each do |axis|
            @io.ioctl(UI_SET_ABSBIT, axis)
          end
          @io.ioctl(UI_SET_PROPBIT, INPUT_PROP_POINTER)

          setup_abs(ABS_X, MAX_X, RESOLUTION)
          setup_abs(ABS_Y, MAX_Y, RESOLUTION)
          setup_abs(ABS_MT_SLOT, @slots - 1, 0)
          setup_abs(ABS_MT_TRACKING_ID, 65535, 0)
          setup_abs(ABS_MT_POSITION_X, MAX_X, RESOLUTION)
          setup_abs(ABS_MT_POSITION_Y, MAX_Y, RESOLUTION)

          # BUS_USB, so libinput does not treat it as an internal touchpad
          setup = [0x03, 0x1234, @product, 0x0001, @name, 0].pack(UINPUT_SETUP_FORMAT)
          @io.ioctl(UI_DEV_SETUP, setup)
          @io.ioctl(UI_DEV_CREATE, 0)
        end

        def setup_abs(code, max, resolution)
          @io.ioctl(UI_ABS_SETUP, [code, 0, 0, max, 0, 0, resolution].pack(UINPUT_ABS_SETUP_FORMAT))
        end

        def update_tool_buttons
          count = @active_slots.size
          write_key(BTN_TOUCH, count.positive? ? 1 : 0)
          TOOL_BUTTONS.each { |n, code| write_key(code, (count == n) ? 1 : 0) }
        end

        def write_key(code, value)
          return if @key_state[code] == value

          @key_state[code] = value
          write_event(EV_KEY, code, value)
        end

        def syn_report
          write_event(EV_SYN, SYN_REPORT, 0)
        end

        def write_event(type, code, value)
          now = Time.now
          @io.syswrite([now.to_i, now.usec, type, code, value].pack(INPUT_EVENT_FORMAT))
        end
      end
    end
  end
end
