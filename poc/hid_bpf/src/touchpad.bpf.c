#include "hid_bpf.h"

struct {
    __uint(type, BPF_MAP_TYPE_ARRAY);
    __uint(max_entries, 1);
    __type(key, __u32);
    __type(value, __u64);
} last_touch SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_RINGBUF);
    __uint(max_entries, 4096);
} edges SEC(".maps");

struct touch_edge {
    __u64 time_ns;
    __u64 touching;
};

SEC("struct_ops/hid_device_event")
int BPF_PROG(track_touch, struct hid_bpf_ctx *hid_ctx, enum hid_report_type type)
{
    // Two finger slots (tip, ID, X, Y), then the contact count.
    if (type != HID_INPUT_REPORT || hid_ctx->size != 13)
        return 0;
    const __u8 *data = hid_bpf_get_data(hid_ctx, 0, 13);
    if (!data)
        return 0;

    __u32 zero = 0;
    __u64 *previous = bpf_map_lookup_elem(&last_touch, &zero);
    __u64 touching = ((data[0] | data[6]) & 1) && data[12] != 0;
    if (previous && *previous != touching) {
        struct touch_edge edge = { bpf_ktime_get_ns(), touching };
        if (!bpf_ringbuf_output(&edges, &edge, sizeof(edge), 0))
            *previous = touching;
    }
    return 0;
}

SEC(".struct_ops.link")
struct hid_bpf_ops touchpad_ops = {
    .hid_device_event = (void *)track_touch,
};

char LICENSE[] SEC("license") = "GPL";
