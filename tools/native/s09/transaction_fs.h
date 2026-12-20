#pragma once
#include <cstdint>
void *s10_fs_create();
void s10_fs_destroy(void *state);
uint32_t s10_fs_exchange(void *state, const uint8_t *request, uint32_t size, uint8_t *response);
