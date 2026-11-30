# frozen_string_literal: true

require_relative "support/e2e"

# End-to-end specs for the touchpad side of POINTER_SCROLL. They create
# touchpads with uinput, run TouchpadRemapper in its own process, and read
# what libinput makes of the virtual touchpad it creates.
#
# They need /dev/uinput, readable /dev/input/event* nodes, a running udev and
# the libinput command (libinput-tools), so they run only with
# FUSUMA_REMAP_E2E=1. CI runs them in the e2e job on a GitHub Actions runner
# VM; a container cannot provide uinput devices to libinput.
RSpec.describe "TouchpadRemapper E2E", :e2e do
  include Fusuma::Plugin::Remap::E2E

  before(:all) do
    skip "set FUSUMA_REMAP_E2E=1 to run the uinput E2E specs" unless ENV["FUSUMA_REMAP_E2E"] == "1"
  end

  after { cleanup_e2e }

  it "turns one-finger motion into finger scrolling while scroll mode is on" do
    source = fake_touchpad("fusuma-e2e-touchpad")
    remapper = start_remapper([source], patterns: [source.name])
    recorder = record(virtual_touchpad_paths(1, remapper).first)

    remapper.scroll(true)
    source.swipe(from: center, by: swipe_by)

    expect(recorder.wait_for(/POINTER_SCROLL_FINGER/)).to be(true), failure_context(remapper, recorder)
    expect(remapper.drain_statuses.map { |s| s["status"] }).to include("begin", "end")
  end

  it "forwards one-finger motion as pointer motion while scroll mode is off" do
    source = fake_touchpad("fusuma-e2e-touchpad")
    remapper = start_remapper([source], patterns: [source.name])
    recorder = record(virtual_touchpad_paths(1, remapper).first)

    remapper.scroll(true)
    remapper.scroll(false)
    source.swipe(from: center, by: swipe_by)

    expect(recorder.wait_for(/POINTER_MOTION/)).to be(true), failure_context(remapper, recorder)
    expect(recorder.event_types).not_to include("POINTER_SCROLL_FINGER")
  end

  it "stops forwarding when another process holds the touchpad (EBUSY)" do
    source = fake_touchpad("fusuma-e2e-touchpad")
    holder = Revdev::EventDevice.new(source.path)
    holder.grab
    remapper = start_remapper([source], patterns: [source.name])
    recorder = record(virtual_touchpad_paths(1, remapper).first)

    wait_until { remapper.log.include?("Failed to grab touchpad") }
    holder.ungrab
    holder.file.close

    # TouchpadRemapper still reports touches to fusuma, but the virtual
    # touchpad stays silent: forwarding is off and the source is not grabbed
    source.swipe(from: center, by: swipe_by)
    wait_until { remapper.drain_statuses.any? { |s| s["status"] == "begin" } }
    sleep 0.3

    expect(recorder.event_types).to be_empty, failure_context(remapper, recorder)
    expect(remapper).to be_alive
  end

  it "recreates the virtual touchpad when the touchpad reconnects" do
    source = fake_touchpad("fusuma-e2e-touchpad")
    remapper = start_remapper([source], patterns: [source.name])
    virtual_touchpad_paths(1, remapper)

    source.destroy
    wait_until { remapper.log.include?("Waiting for touchpad to reconnect") }
    wait_until { Fusuma::Plugin::Remap::FakeUinputTouchpad.event_paths("fusuma_virtual_touchpad").empty? }

    reconnected = fake_touchpad("fusuma-e2e-touchpad")
    # DeviceSelector polls every 3 seconds
    wait_until(timeout: 15) { remapper.log.include?("Touchpad reconnected") }
    recorder = record(virtual_touchpad_paths(1, remapper).first)

    reconnected.swipe(from: center, by: swipe_by)

    expect(recorder.wait_for(/POINTER_MOTION/)).to be(true), failure_context(remapper, recorder)
    expect(remapper).to be_alive
  end

  it "creates one virtual touchpad per source touchpad and forwards each" do
    first = fake_touchpad("fusuma-e2e-touchpad-a")
    second = fake_touchpad("fusuma-e2e-touchpad-b", product: 0x5679)
    remapper = start_remapper([first, second], patterns: [first.name, second.name])

    # The order of the event nodes need not follow the order of the sources,
    # so record both and swipe on each source in turn
    recorders = virtual_touchpad_paths(2, remapper).map { |path| record(path) }
    remapper.scroll(true)

    first.swipe(from: center, by: swipe_by)
    second.swipe(from: center, by: swipe_by)

    scrolled = recorders.map { |recorder| recorder.wait_for(/POINTER_SCROLL_FINGER/) }
    expect(scrolled).to eq([true, true]), failure_context(remapper, recorders.first) + recorders.last.lines.join
  end
end
