#include "hid_bpf.h"

struct {
    __uint(type, BPF_MAP_TYPE_HASH);
    __uint(max_entries, 256);
    __type(key, __u32);
    __type(value, __u64);
} layers SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_ARRAY);
    __uint(max_entries, 1);
    __type(key, __u32);
    __type(value, __u64);
} active_layer SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_HASH);
    __uint(max_entries, 256);
    __type(key, __u32);
    __type(value, __u64);
} macros SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_ARRAY);
    __uint(max_entries, 1);
    __type(key, __u32);
    __type(value, __u64);
} preserve_order SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_ARRAY);
    __uint(max_entries, 1);
    __type(key, __u32);
    __type(value, __u64);
} pending SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_ARRAY);
    __uint(max_entries, 1);
    __type(key, __u32);
    __type(value, __u64);
} completed SEC(".maps");

/* The resolved usage stays here until its release, including after pending clears. */
struct {
    __uint(type, BPF_MAP_TYPE_ARRAY);
    __uint(max_entries, 256);
    __type(key, __u32);
    __type(value, __u64);
} deferred SEC(".maps");

/* One entry per slot in the preceding unmodified input report. */
struct {
    __uint(type, BPF_MAP_TYPE_ARRAY);
    __uint(max_entries, 6);
    __type(key, __u32);
    __type(value, __u64);
} previous SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_RINGBUF);
    __uint(max_entries, 4096);
} events SEC(".maps");

struct macro_event {
    __u64 id;
    __u64 sequence;
    __u32 usage;
    __u32 pressed;
};

static __always_inline int contains(const __u8 *keys, __u8 usage, int length)
{
#pragma unroll
    for (int i = 0; i < 6; i++)
        if (i < length && keys[i] == usage)
            return 1;
    return 0;
}

static __always_inline int emit_edge(__u64 *pending_sequence, __u64 id, __u32 usage, __u32 pressed)
{
    struct macro_event *event = bpf_ringbuf_reserve(&events, sizeof(*event), 0);
    if (!event)
        return -1;

    event->id = id;
    event->sequence = ++*pending_sequence;
    event->usage = usage;
    event->pressed = pressed;
    bpf_ringbuf_submit(event, 0);
    return 0;
}

static __always_inline void release_key(__u64 *pending_sequence, __u32 usage)
{
    __u64 *queued = bpf_map_lookup_elem(&deferred, &usage);
    if (queued && *queued) {
        emit_edge(pending_sequence, 0, *queued, 0);
        *queued = 0;
        return;
    }
    const __u64 *macro = bpf_map_lookup_elem(&macros, &usage);
    if (macro)
        emit_edge(pending_sequence, *macro, usage, 0);
}

SEC("struct_ops/hid_device_event")
int BPF_PROG(remap_input, struct hid_bpf_ctx *hid_ctx, enum hid_report_type type)
{
    if (type != HID_INPUT_REPORT || hid_ctx->size != 8)
        return 0;

    __u8 *data = hid_bpf_get_data(hid_ctx, 0, 8);
    if (!data)
        return 0;

    __u8 current[6];
    __u8 old[6];

#pragma unroll
    for (__u32 i = 0; i < 6; i++) {
        current[i] = data[i + 2];
        /* HID usages 1 through 3 represent keyboard errors. */
        if (current[i] && current[i] <= 3)
            return 0;
    }

#pragma unroll
    for (__u32 i = 0; i < 6; i++) {
        __u32 slot = i;
        __u64 *entry = bpf_map_lookup_elem(&previous, &slot);
        old[i] = entry ? *entry : 0;
        if (entry)
            *entry = current[i];
    }

    __u32 zero = 0;
    const __u64 *selected = bpf_map_lookup_elem(&active_layer, &zero);
    __u32 layer = selected ? *selected & 0xffff : 0;
    const __u64 *ordering = bpf_map_lookup_elem(&preserve_order, &zero);
    __u64 *pending_sequence = bpf_map_lookup_elem(&pending, &zero);
    const volatile __u64 *completed_sequence = bpf_map_lookup_elem(&completed, &zero);
    if (!pending_sequence || !completed_sequence)
        return 0;

#pragma unroll
    for (int i = 0; i < 6; i++) {
        if (old[i] && !contains(current, old[i], 6) && !contains(old, old[i], i))
            release_key(pending_sequence, old[i]);
    }

#pragma unroll
    for (int i = 0; i < 6; i++) {
        __u32 usage = current[i];
        if (!usage)
            continue;

        int fresh = !contains(old, usage, 6) && !contains(current, usage, i);
        const __u64 *macro = bpf_map_lookup_elem(&macros, &usage);
        if (macro) {
            if (fresh)
                emit_edge(pending_sequence, *macro, usage, 1);
            data[i + 2] = 0;
            continue;
        }

        __u32 key = (layer << 16) | usage;
        const __u64 *mapped = bpf_map_lookup_elem(&layers, &key);
        __u32 output = mapped && *mapped >= 4 && *mapped <= 0xff ? *mapped : usage;
        __u64 *queued = bpf_map_lookup_elem(&deferred, &usage);
        if (queued && fresh && ordering && *ordering &&
            *pending_sequence != *completed_sequence &&
            !emit_edge(pending_sequence, 0, output, 1))
            *queued = output;
        data[i + 2] = queued && *queued ? 0 : output;
    }
    return 0;
}

SEC(".struct_ops.link")
struct hid_bpf_ops remap_ops = {
    .hid_device_event = (void *)remap_input,
};

char LICENSE[] SEC("license") = "GPL";
