// The byte-heavy part of sending a screenshot, about 0.02 ms where Foundation takes about 0.8.
#include "fast.h"
#include <arm_neon.h>
static const char T[65] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
size_t dive_base64(const uint8_t *in, size_t n, uint8_t *out) {
    uint8_t *o = out; size_t i = 0;
    const uint8x16x4_t t = vld1q_u8_x4((const uint8_t *)T);
    const uint8x16_t m = vdupq_n_u8(0x3f);
    for (; i + 48 <= n; i += 48, o += 64) {
        uint8x16x3_t s = vld3q_u8(in + i); uint8x16x4_t r;
        r.val[0] = vshrq_n_u8(s.val[0], 2);
        r.val[1] = vandq_u8(vorrq_u8(vshlq_n_u8(s.val[0], 4), vshrq_n_u8(s.val[1], 4)), m);
        r.val[2] = vandq_u8(vorrq_u8(vshlq_n_u8(s.val[1], 2), vshrq_n_u8(s.val[2], 6)), m);
        r.val[3] = vandq_u8(s.val[2], m);
        for (int k = 0; k < 4; k++) r.val[k] = vqtbl4q_u8(t, r.val[k]);
        vst4q_u8(o, r);
    }
    for (; i < n; i += 3) {
        uint32_t v = in[i] << 16 | (i + 1 < n ? in[i + 1] << 8 : 0) | (i + 2 < n ? in[i + 2] : 0);
        *o++ = T[v >> 18]; *o++ = T[v >> 12 & 63]; *o++ = i + 1 < n ? T[v >> 6 & 63] : '='; *o++ = i + 2 < n ? T[v & 63] : '=';
    }
    return o - out;
}
size_t dive_escape(const uint8_t *in, size_t n, uint8_t *out) {
    uint8_t *o = out; static const char H[] = "0123456789abcdef";
    for (size_t i = 0; i < n; i++) {
        uint8_t c = in[i];
        if (c == '"' || c == '\\') { *o++ = '\\'; *o++ = c; }
        else if (c >= 0x20) *o++ = c;
        else if (c == '\n') { *o++ = '\\'; *o++ = 'n'; }
        else { *o++ = '\\'; *o++ = 'u'; *o++ = '0'; *o++ = '0'; *o++ = H[c >> 4]; *o++ = H[c & 15]; }
    }
    return o - out;
}
