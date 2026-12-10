#include "hid_bpf.h"

struct {
    __uint(type, BPF_MAP_TYPE_ARRAY);
    __uint(max_entries, 1);
    __type(key, __u32);
    __type(value, __u64);
} touch_state SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_HASH);
    __uint(max_entries, 256);
    __type(key, __u32);
    __type(value, __u64);
} mouse_keys SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_ARRAY);
    __uint(max_entries, 1);
    __type(key, __u32);
    __type(value, __u64);
} previous_keys SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_ARRAY);
    __uint(max_entries, 256);
    __type(key, __u32);
    __type(value, __u64);
} routed_buttons SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_RINGBUF);
    __uint(max_entries, 4096);
} mouse_edges SEC(".maps");

struct mouse_edge {
    __u32 button;
    __u32 pressed;
};

static __always_inline int emit_edge(__u32 button, __u32 pressed)
{
    struct mouse_edge edge = { button, pressed };
    return bpf_ringbuf_output(&mouse_edges, &edge, sizeof(edge), 0);
}

SEC("struct_ops/hid_device_event")
int BPF_PROG(route_touch_keys, struct hid_bpf_ctx *hid_ctx, enum hid_report_type type)
{
    if (type != HID_INPUT_REPORT || hid_ctx->size != 8)
        return 0;
    __u8 *data = hid_bpf_get_data(hid_ctx, 0, 8);
    if (!data)
        return 0;

    __u64 current = 0;
#pragma unroll
    for (int i = 0; i < 6; i++) {
        __u8 usage = data[i + 2];
        if (usage && usage < 4)
            return 0;
        current |= (__u64)usage << (i * 8);
    }

    __u32 zero = 0;
    __u64 *previous = bpf_map_lookup_elem(&previous_keys, &zero);
    if (!previous)
        return 0;
    __u64 old = *previous;
    *previous = current;

#pragma clang loop unroll(disable)
    for (int i = 0; i < 6; i++) {
        __u32 usage = (__u8)(old >> (i * 8));
        if (!usage || has_boot_usage(current, usage))
            continue;
        __u64 *routed = bpf_map_lookup_elem(&routed_buttons, &usage);
        if (routed && *routed) {
            emit_edge(*routed, 0);
            *routed = 0;
        }
    }

    const __u64 *touching = bpf_map_lookup_elem(&touch_state, &zero);
    int use_layer = touching && *touching;

#pragma clang loop unroll(disable)
    for (int i = 0; i < 6; i++) {
        __u32 usage = (__u8)(current >> (i * 8));
        if (!usage)
            continue;
        __u64 *routed = bpf_map_lookup_elem(&routed_buttons, &usage);
        if (!routed)
            continue;
        if (!*routed && use_layer && !has_boot_usage(old, usage)) {
            const __u64 *button = bpf_map_lookup_elem(&mouse_keys, &usage);
            if (button && *button > 0 && *button <= 3 && !emit_edge(*button, 1))
                *routed = *button;
        }
        if (*routed)
            data[i + 2] = 0;
    }
    return 0;
}

SEC(".struct_ops.link")
struct hid_bpf_ops touch_keys_ops = {
    .hid_device_event = (void *)route_touch_keys,
};

char LICENSE[] SEC("license") = "GPL";
