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
sudo modprobe hid_multitouch
sudo ./build/bin/touch_relay_poc
```

## Results

The program asserts both remap layers, F1 suppression, and the H/I
press and release events. It sends D immediately after F1 twice, with
ordering disabled for the baseline and enabled for the second trial.
During a macro, new ordinary key presses go through the ring buffer.
The helper emits the macro and deferred edges in that order. Their
releases stay on the output device even after the helper clears pending.
Pending lasts until the helper acknowledges the latest sequence after
emission. BPF owns the sequence counter and the helper owns the
acknowledgment, so the helper cannot overwrite a new pending edge.
The evdev check asserts that D follows I's release and reports D's
send-to-evdev time in both trials and the difference.

The sequenced test sends D before the helper drains the ring. Ring
overflow, modifier routing, and concurrent HID callbacks on one device
are outside the PoC.

Clang 18 compiled the BPF object. `melocore gen` and `spin build` passed
with libbpf 1.5.0 in the development container. The container has no
`/dev/uhid`.

Both layers and the F1 macro passed on Linux `7.0.0-1020-azure` with
libbpf 1.6.3. D reached evdev 80 microseconds before the macro's H press
in that run. See the [Actions log](https://github.com/iberianpig/fusuma-plugin-remap/actions/runs/48357426196).

## HHKB Studio drift

The drift check uses an equivalent USB descriptor and a public HHKB
Studio descriptor for the Bluetooth fixture. The deadzone is one count
on each axis in this test. When both axes are inside the deadzone and
no buttons are down, the filter zeroes X and Y. Wheel, pan, button reports,
and Bluetooth keyboard reports keep their data.

Zeroing X and Y suppresses cursor creep. The report still reaches hidraw,
so thumbsense can still register a touch when the stick sends an
untouched report. A finger resting on the stick also produces valid
zero-movement reports that thumbsense uses to detect touch. The filter
preserves these reports. Distinguishing genuine touch from untouched
reports requires evidence beyond the X and Y values used by this filter.

[USB parser](https://github.com/iberianpig/fusuma-plugin-thumbsense/blob/main/lib/fusuma/plugin/inputs/hidraw/hhkb_usb_parser.rb)
and [Bluetooth parser](https://github.com/iberianpig/fusuma-plugin-thumbsense/blob/main/lib/fusuma/plugin/inputs/hidraw/hhkb_bluetooth_parser.rb).
[Public HHKB Studio descriptor](https://gist.github.com/ogatatsu/6e1e9970d55975f0cd44fc50bd82d373).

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
