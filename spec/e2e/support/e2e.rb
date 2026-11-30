# frozen_string_literal: true

require "json"
require "rbconfig"
require "timeout"
require "tmpdir"
require "revdev"
require_relative "../../helpers/fake_uinput_touchpad"

module Fusuma
  module Plugin
    module Remap
      # Helpers for the uinput E2E specs
      module E2E
        VIRTUAL_NAME = "fusuma_virtual_touchpad"
        RUNNER = File.expand_path("touchpad_remapper_runner.rb", __dir__)
        LIB_DIR = File.expand_path("../../../lib", __dir__)

        # A point well inside the area PalmDetection accepts
        CENTER = [1200, 800].freeze
        SWIPE = [450, 450].freeze

        # Runs TouchpadRemapper and collects the status lines it writes for fusuma
        class RemapperProcess
          attr_reader :log_path

          def initialize(sources:, patterns:, pointer_scroll: true)
            @log_path = File.join(Dir.mktmpdir("fusuma-remap-e2e"), "remapper.log")
            config = {log: @log_path, sources: sources, patterns: patterns, pointer_scroll: pointer_scroll}
            status_reader, status_writer = IO.pipe
            control_reader, @control = IO.pipe
            @pid = Process.spawn(
              RbConfig.ruby, "-I", LIB_DIR, RUNNER, config.to_json,
              :in => control_reader, 3 => status_writer
            )
            status_writer.close
            control_reader.close
            @control.sync = true
            @statuses = Queue.new
            @status_thread = Thread.new do
              status_reader.each_line { |line| @statuses << JSON.parse(line) }
            end
          end

          def scroll(enabled)
            @control.puts(enabled ? "on" : "off")
            sleep 0.2
          end

          # @return [Array<Hash>] status lines received so far
          def drain_statuses
            lines = []
            lines << @statuses.pop until @statuses.empty?
            lines
          end

          def log
            File.exist?(@log_path) ? File.read(@log_path) : ""
          end

          def alive?
            Process.waitpid(@pid, Process::WNOHANG).nil?
          end

          def stop
            Process.kill(:TERM, @pid)
            Timeout.timeout(5) { Process.wait(@pid) }
          rescue Errno::ESRCH, Errno::ECHILD
            nil
          rescue Timeout::Error
            Process.kill(:KILL, @pid)
            Process.wait(@pid)
          ensure
            @control.close unless @control.closed?
            @status_thread.join(1)
          end
        end

        # Runs `libinput debug-events` on one device and collects its lines
        class LibinputRecorder
          def initialize(path)
            @reader, writer = IO.pipe
            @pid = Process.spawn("libinput", "debug-events", "--device", path, out: writer, err: writer)
            writer.close
            @lines = Queue.new
            @thread = Thread.new { @reader.each_line { |line| @lines << line } }
            wait_for(/DEVICE_ADDED/)
          end

          def wait_for(pattern, timeout: 5)
            deadline = Time.now + timeout
            until Time.now > deadline
              return true if lines.any? { |line| line.match?(pattern) }

              sleep 0.05
            end
            false
          end

          def lines
            @seen ||= []
            @seen << @lines.pop until @lines.empty?
            @seen
          end

          def event_types
            lines.filter_map { |line| line[/\b(POINTER_\w+|GESTURE_\w+)/, 1] }.uniq
          end

          def stop
            Process.kill(:TERM, @pid)
            Process.wait(@pid)
            @thread.join(1)
          rescue Errno::ESRCH, Errno::ECHILD
            nil
          end
        end

        # Methods for the example group, which includes this module

        def center
          CENTER
        end

        def swipe_by
          SWIPE
        end

        def wait_until(timeout: 10, interval: 0.05)
          deadline = Time.now + timeout
          until (result = yield)
            raise "timed out after #{timeout}s" if Time.now > deadline

            sleep interval
          end
          result
        end

        # @param remapper [RemapperProcess] whose log explains a timeout
        def virtual_touchpad_paths(count, remapper)
          FakeUinputTouchpad.wait_for_event_paths(VIRTUAL_NAME, count: count)
        rescue RuntimeError => e
          raise e, e.message + failure_context(remapper)
        end

        def fake_touchpad(name, **options)
          FakeUinputTouchpad.new(name: name, **options).tap { |touchpad| e2e_touchpads << touchpad }
        end

        def start_remapper(sources, patterns:, pointer_scroll: true)
          RemapperProcess.new(sources: sources.map(&:path), patterns: patterns, pointer_scroll: pointer_scroll)
            .tap { |process| e2e_processes << process }
        end

        def record(path)
          LibinputRecorder.new(path).tap { |recorder| e2e_processes << recorder }
        end

        def failure_context(remapper, recorder = nil)
          context = +"\n--- remapper log ---\n#{remapper.log}"
          context << "\n--- libinput ---\n#{recorder.lines.join}" if recorder
          context
        end

        # Stops the processes and removes the touchpads an example made, then
        # waits for the virtual touchpads to go so the next example can count them
        def cleanup_e2e
          e2e_processes.reverse_each(&:stop)
          e2e_touchpads.each(&:destroy)
          wait_until(timeout: 5) { FakeUinputTouchpad.event_paths(VIRTUAL_NAME).empty? }
        end

        private

        def e2e_touchpads
          @e2e_touchpads ||= []
        end

        def e2e_processes
          @e2e_processes ||= []
        end
      end
    end
  end
end
