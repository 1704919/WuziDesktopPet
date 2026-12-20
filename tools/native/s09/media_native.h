#pragma once
#include <stdint.h>
extern "C" __declspec(dllexport) void *s09_theora_create();
extern "C" __declspec(dllexport) void s09_theora_destroy(void*);
extern "C" __declspec(dllexport) uint32_t s09_theora_exchange(void*,const uint8_t*,uint32_t,uint8_t*);
extern "C" __declspec(dllexport) uint32_t s09_media_aux_exchange(void*,const uint8_t*,uint32_t,uint8_t*);
extern "C" __declspec(dllexport) uint32_t s09_run_worker(const uint8_t*,uint32_t,uint8_t*);
