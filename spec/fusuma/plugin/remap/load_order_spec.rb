require "spec_helper"

# Loading fusuma/device makes fusuma discover and require its plugins, this
# gem's included. A file that is first to be required must not start that
# discovery before the constants other files read as they load are defined.
#
# fusuma only discovers plugins under a directory named fusuma-plugin-*, so
# these fail as intended only in such a checkout (CI and an installed gem).
RSpec.describe "Load order" do
  %w[
    fusuma/plugin/remap/device_selector
    fusuma/plugin/remap/touchpad_remapper
    fusuma/plugin/remap/keyboard_remapper
    fusuma/plugin/inputs/remap_touchpad_input
    fusuma/plugin/inputs/remap_keyboard_input
  ].each do |feature|
    it "loads when #{feature} is required first" do
      script = %(require "fusuma/multi_logger"; require "#{feature}"; print "ok")
      output = `bundle exec ruby -Ilib -e '#{script}' 2>&1`
      expect([$?.success?, output]).to eq([true, "ok"])
    end
  end
end
