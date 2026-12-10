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

/* The low byte is the original usage, the next byte its redirected button. */
struct {
    __uint(type, BPF_MAP_TYPE_ARRAY);
    __uint(max_entries, 6);
    __type(key, __u32);
    __type(value, __u64);
} held_keys SEC(".maps");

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

    __u8 keys[6];
    __u64 before[6];
#pragma unroll
    for (__u32 i = 0; i < 6; i++) {
        keys[i] = data[i + 2];
        if (keys[i] && keys[i] < 4)
            return 0;
    }

#pragma unroll
    for (int i = 0; i < 6; i++) {
#pragma unroll
        for (int j = 0; j < 6; j++) {
            if (j < i && keys[j] == keys[i]) {
                keys[i] = 0;
                data[i + 2] = 0;
            }
        }
    }

#pragma unroll
    for (__u32 i = 0; i < 6; i++) {
        __u32 slot = i;
        __u64 *entry = bpf_map_lookup_elem(&held_keys, &slot);
        before[i] = entry ? *entry : 0;
        if (!(before[i] >> 8))
            continue;

        int still_held = 0;
#pragma unroll
        for (int j = 0; j < 6; j++)
            if (keys[j] == (__u8)before[i])
                still_held = 1;
        if (!still_held)
            emit_edge(before[i] >> 8, 0);
    }

    __u32 zero = 0;
    const __u64 *touching = bpf_map_lookup_elem(&touch_state, &zero);

#pragma unroll
    for (__u32 i = 0; i < 6; i++) {
        __u32 usage = keys[i];
        __u64 route = usage;
        int held = 0;
        if (usage) {
#pragma unroll
            for (int j = 0; j < 6; j++) {
                if (usage == (__u8)before[j]) {
                    route = before[j];
                    held = 1;
                }
            }
            if (!held && touching && *touching) {
                const __u64 *button = bpf_map_lookup_elem(&mouse_keys, &usage);
                if (button && *button > 0 && *button <= 3 && !emit_edge(*button, 1))
                    route |= *button << 8;
            }
            if (route >> 8)
                data[i + 2] = 0;
        }
        __u32 slot = i;
        __u64 *entry = bpf_map_lookup_elem(&held_keys, &slot);
        if (entry)
            *entry = route;
    }
    return 0;
}

SEC(".struct_ops.link")
struct hid_bpf_ops touch_keys_ops = {
    .hid_device_event = (void *)route_touch_keys,
};

char LICENSE[] SEC("license") = "GPL";
