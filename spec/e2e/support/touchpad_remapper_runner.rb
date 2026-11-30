# frozen_string_literal: true

# Runs TouchpadRemapper in its own process for the E2E specs.
#
#   ruby -Ilib spec/e2e/support/touchpad_remapper_runner.rb CONFIG_JSON
#
# CONFIG_JSON keys:
#   log            path of the log file (MultiLogger, debug on)
#   sources        event node paths of the source touchpads
#   patterns       touchpad name patterns, used when a touchpad reconnects
#   pointer_scroll whether POINTER_SCROLL forwarding is requested
#
# The touch status lines TouchpadRemapper writes for fusuma go to fd 3.
# Each "on" / "off" line on stdin is sent through the ScrollChannel, as the
# keyboard remapper does when a POINTER_SCROLL key is pressed or released.

require "json"
require "fusuma/multi_logger"

config = JSON.parse(ARGV.fetch(0))
Fusuma::MultiLogger.filepath = config.fetch("log")
Fusuma::MultiLogger.instance.debug_mode = true

# Load fusuma's plugin base first, as exe/fusuma-touchpad-remap does. Requiring
# touchpad_remapper first makes fusuma discover the plugins while
# device_selector.rb is still loading, and keyboard_remapper.rb then reads
# DeviceSelector before it is defined.
require "fusuma/plugin/inputs/input"
require "fusuma/plugin/remap/touchpad_remapper"

channel = Fusuma::Plugin::Remap::ScrollChannel.instance
Thread.new do
  $stdin.each_line do |line|
    case line.strip
    when "on" then channel.send_scroll(true)
    when "off" then channel.send_scroll(false)
    end
  end
end

fusuma_writer = IO.for_fd(3, "w")
fusuma_writer.sync = true

Fusuma::Plugin::Remap::TouchpadRemapper.new(
  fusuma_writer: fusuma_writer,
  source_touchpads: config.fetch("sources").map { |path| Revdev::EventDevice.new(path) },
  touchpad_name_patterns: config.fetch("patterns"),
  pointer_scroll_enabled: config.fetch("pointer_scroll"),
  scroll_channel: channel
).run
