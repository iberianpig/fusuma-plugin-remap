# HID-BPF key remap proof of concept

The helper attaches one HID-BPF object to a yuuhi USB boot-keyboard stand-in.
The kernel rewrites A to B or C according to the active layer. It removes F1
and sends its press and release through a ring buffer. The helper types
`hi` on a second UHID device. Its descriptor includes a mouse-button report.

## Requirements

Use 64-bit little-endian Linux with `struct hid_bpf_ops` in kernel BTF,
`/dev/uhid`, evdev, libbpf 1.5 or newer, and root for the runtime check.
Build with Clang's BPF target, the libbpf headers, and Spinel. The workflow
pins Spinel to `b3feda01f806bea481c7a245b81a057154a9a26f`. Build it
with `make deps` followed by `make` and add its `bin` directory to PATH.

## Build and run

From this directory:

```sh
git clone https://github.com/udzura/melocore.git /tmp/hid-remap-melocore
git -C /tmp/hid-remap-melocore checkout 7653be46d582f41e82708bfaae725a013719f95b
(cd /tmp/hid-remap-melocore && spin build)
make generate MELOCORE=/tmp/hid-remap-melocore/build/bin/melocore
spin build
sudo ./build/bin/hid_remap_poc
sudo ./build/bin/hhkb_drift_poc
sudo ./build/bin/touch_relay_poc
```

## Results

The program asserts both remap layers, F1 suppression, and the H/I
press and release events. It prints the observed order using timestamps
from both evdev devices after sending D immediately after F1. It exits
with a nonzero status if an assertion fails. A pending-macro ordering
mechanism is outside this measurement.

Clang 18 compiled the BPF object. `melocore gen` and `spin build` passed
with libbpf 1.5.0 in the development container. The container has no
`/dev/uhid`.

Both layers and the F1 macro passed on Linux `7.0.0-1020-azure` with
libbpf 1.6.3. D reached evdev 80 microseconds before the macro's H press
in that run. See the [Actions log](https://github.com/iberianpig/fusuma-plugin-remap/actions/runs/48357426196).

## HHKB Studio drift

The drift check uses equivalent USB and Bluetooth descriptors for the
report formats documented in the thumbsense parsers. The deadzone is one
count on each axis in this test. When both axes are inside the deadzone and
no buttons are down, the filter zeroes X and Y. Wheel, pan, button reports,
and Bluetooth keyboard reports keep their data.

The check reads hidraw because thumbsense reads those reports. A neutral
mouse report still reaches hidraw after filtering. In thumbsense, decode
the five-byte mouse payload after removing the Bluetooth report ID where
applicable. If all five fields are zero, ignore that report and keep the
existing touch timeout deadline. Movement, button and scroll reports can
use the existing touch logic.

[USB parser](https://github.com/iberianpig/fusuma-plugin-thumbsense/blob/main/lib/fusuma/plugin/inputs/hidraw/hhkb_usb_parser.rb)
and [Bluetooth parser](https://github.com/iberianpig/fusuma-plugin-thumbsense/blob/main/lib/fusuma/plugin/inputs/hidraw/hhkb_bluetooth_parser.rb).

## Touchpad relay

The touchpad and keyboard have separate BPF objects. The touchpad object
uses tip switches and a contact count from an emulated two-contact
descriptor. It forwards touch transitions and leaves the HID report intact.
Ruby relays each transition to the keyboard's `touch_state`. With touch
active, the keyboard object sends J press and release edges to the helper,
which emits BTN_LEFT through the separate output device. The release
follows the route chosen on press, even if touch ends first.

The check reads BTN_LEFT from evdev and verifies that the next J reaches
the source keyboard after touch ends. The reported relay time runs from
the BPF edge timestamp through completion of the keyboard map update.
