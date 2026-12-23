#pragma once
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/// JSON-escapes text. Returns bytes written; out needs 6x room.
size_t dive_escape(const uint8_t *in, size_t n, uint8_t *out);
/// Base64 with NEON. Returns bytes written; out needs 4*((n+2)/3).
size_t dive_base64(const uint8_t *in, size_t n, uint8_t *out);
#ifdef __cplusplus
}
#endif
