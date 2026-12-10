#include "hid_bpf.h"

const volatile __u32 deadzone = 1;
const volatile __u32 report_id = 0;

static __always_inline void filter_mouse(__u8 *data)
{
    __s32 x = (__s8)data[1];
    __s32 y = (__s8)data[2];
    __s32 limit = deadzone;

    if (data[0] || limit < 0 || limit > 127)
        return;
    if (x >= -limit && x <= limit && y >= -limit && y <= limit) {
        data[1] = 0;
        data[2] = 0;
    }
}

SEC("struct_ops/hid_device_event")
int BPF_PROG(filter_hhkb, struct hid_bpf_ctx *hid_ctx, enum hid_report_type type)
{
    if (type != HID_INPUT_REPORT)
        return 0;

    if (report_id == 0 && hid_ctx->size == 5) {
        __u8 *data = hid_bpf_get_data(hid_ctx, 0, 5);
        if (data)
            filter_mouse(data);
    } else if (report_id == 1 && hid_ctx->size == 6) {
        __u8 *data = hid_bpf_get_data(hid_ctx, 0, 6);
        if (data && data[0] == 1)
            filter_mouse(data + 1);
    }
    return 0;
}

SEC(".struct_ops.link")
struct hid_bpf_ops hhkb_ops = {
    .hid_device_event = (void *)filter_hhkb,
};

char LICENSE[] SEC("license") = "GPL";
