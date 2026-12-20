#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Internal application ABI, not a character-package extension interface. */
enum { S09_CHUNK = 16384, S09_HEADER = 64, S09_ARENA = 65536 };
enum { S09_MORE = 0, S09_END = 1, S09_ARGUMENT = -1, S09_INPUT_LIMIT = -2,
       S09_OUTPUT_LIMIT = -3, S09_STEP_LIMIT = -4, S09_MALFORMED = -5,
       S09_TRUNCATED = -6, S09_NO_PROGRESS = -7, S09_TRAILING = -8,
       S09_MEMORY = -9, S09_STATE = -10 };
__declspec(dllexport) void *s09_create(void);
__declspec(dllexport) void s09_destroy(void *p);
/* Request: little-endian opcode (0 begin, 1 step, 2 crc).
 * begin: u32 mode (0 raw, 1 zlib), u64 input cap, u64 output cap, u32 steps.
 * step: u32 output capacity, u32 final_input, u32 reserved=0, then input.
 * crc: u32 previous crc, then bytes. No input/output is retained by this ABI.
 * Response is a 64-byte metrics header followed by this step's output.
 * Caller provides a fixed S09_HEADER+S09_CHUNK response buffer.
 */
__declspec(dllexport) uint32_t s09_exchange(void *p, const uint8_t *request,
                                         uint32_t length, uint8_t *response);
#ifdef __cplusplus
}
#endif
