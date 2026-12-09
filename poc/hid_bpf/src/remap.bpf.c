#include <linux/bpf.h>
#include <linux/hid.h>
#include <bpf/bpf_helpers.h>
#include <bpf/bpf_tracing.h>

struct hid_bpf_ctx {
    __s32 size;
} __attribute__((preserve_access_index));

struct hid_bpf_ops {
    int hid_id;
    int (*hid_device_event)(struct hid_bpf_ctx *, enum hid_report_type, __u64);
};

extern __u8 *hid_bpf_get_data(struct hid_bpf_ctx *ctx, unsigned int offset,
                             unsigned long size) __ksym;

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

static __always_inline void emit_macro(__u32 usage, __u32 pressed)
{
    const __u64 *id = bpf_map_lookup_elem(&macros, &usage);
    if (id) {
        struct macro_event event = { *id, usage, pressed };
        bpf_ringbuf_output(&events, &event, sizeof(event), 0);
    }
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

#pragma unroll
    for (int i = 0; i < 6; i++) {
        if (old[i] && !contains(current, old[i], 6) && !contains(old, old[i], i))
            emit_macro(old[i], 0);
    }

#pragma unroll
    for (int i = 0; i < 6; i++) {
        __u32 usage = current[i];
        if (!usage)
            continue;

        const __u64 *macro = bpf_map_lookup_elem(&macros, &usage);
        if (macro) {
            if (!contains(old, usage, 6) && !contains(current, usage, i)) {
                struct macro_event event = { *macro, usage, 1 };
                bpf_ringbuf_output(&events, &event, sizeof(event), 0);
            }
            data[i + 2] = 0;
        } else {
            __u32 key = (layer << 16) | usage;
            const __u64 *mapped = bpf_map_lookup_elem(&layers, &key);
            if (mapped && *mapped >= 4 && *mapped <= 0xff)
                data[i + 2] = *mapped;
        }
    }
    return 0;
}

SEC(".struct_ops.link")
struct hid_bpf_ops remap_ops = {
    .hid_device_event = (void *)remap_input,
};

char LICENSE[] SEC("license") = "GPL";
