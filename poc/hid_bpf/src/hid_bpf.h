#ifndef POC_HID_BPF_H
#define POC_HID_BPF_H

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

static __always_inline int has_boot_usage(__u64 keys, __u8 usage)
{
    // XOR turns matching bytes into zero. Subtracting one sets the high
    // bit of a zero byte, which was clear before subtraction.
    __u64 bytes = keys ^ (0x0101010101010101ULL * usage);
    return ((bytes - 0x0101010101010101ULL) & ~bytes & 0x0000808080808080ULL) != 0;
}

#endif
