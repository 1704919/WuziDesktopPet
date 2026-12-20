#include "bounded_inflate.h"
#include "vendor/zlib.h"
#include <algorithm>
#include <cstring>
#include <new>

namespace {
uint32_t u32(const uint8_t *p) { uint32_t v; std::memcpy(&v,p,4); return v; }
uint64_t u64(const uint8_t *p) { uint64_t v; std::memcpy(&v,p,8); return v; }
void put32(uint8_t *p,uint32_t v) { std::memcpy(p,&v,4); }
void put64(uint8_t *p,uint64_t v) { std::memcpy(p,&v,8); }
struct State {
    z_stream z{};
    alignas(16) uint8_t arena[S09_ARENA]{};
    uint64_t input_limit=0, output_limit=0, total_in=0, total_out=0;
    uint32_t arena_used=0, steps=0, step_limit=0, crc=0;
    int code=S09_STATE, zcode=Z_OK;
    bool initialized=false, ended=false;
    ~State() { if(initialized) inflateEnd(&z); }
};
voidpf allocate(voidpf opaque, uInt count, uInt size) {
    auto &s=*static_cast<State*>(opaque);
    const uint64_t bytes=uint64_t(count)*size;
    const uint64_t aligned=(bytes+15)&~uint64_t(15);
    if(aligned>S09_ARENA-s.arena_used) return nullptr;
    void *p=s.arena+s.arena_used;
    s.arena_used+=static_cast<uint32_t>(aligned);
    return p;
}
void release(voidpf,voidpf) {} // Arena lives until end/reset; never reused mid-stream.
void header(State &s,uint8_t *r,uint32_t used=0,uint32_t made=0,
            uint32_t supplied=0,uint32_t granted=0) {
    std::memset(r,0,S09_HEADER);
    put32(r,s.code); put32(r+4,used); put32(r+8,made); put32(r+12,s.ended);
    put64(r+16,s.total_in); put64(r+24,s.total_out); put32(r+32,s.crc);
    put32(r+36,s.steps); put32(r+40,s.arena_used); put32(r+44,supplied);
    put32(r+48,granted); put32(r+52,s.zcode);
}
}

void *s09_create() { return new(std::nothrow) State; }
void s09_destroy(void *p) { delete static_cast<State*>(p); }
uint32_t s09_exchange(void *p,const uint8_t *q,uint32_t n,uint8_t *r) {
    auto &s=*static_cast<State*>(p);
    if(!q || n<4 || n>S09_CHUNK+32) { s.code=S09_ARGUMENT; header(s,r); return S09_HEADER; }
    const uint32_t op=u32(q);
    if(op==2) { // Pure incremental CRC, also used for Stored and PNG chunk CRCs.
        if(n<8 || n-8>S09_CHUNK) { s.code=S09_ARGUMENT; header(s,r); return S09_HEADER; }
        std::memset(r,0,S09_HEADER);
        put32(r+32,crc32(u32(q+4),q+8,n-8)); return S09_HEADER;
    }
    if(op==0) {
        if(s.initialized) inflateEnd(&s.z);
        s.initialized=false; s.z={}; s.arena_used=0; s.steps=0;
        s.total_in=0; s.total_out=0; s.crc=0; s.ended=false; s.zcode=Z_OK;
        s.code=S09_ARGUMENT;
        if(n!=28 || u32(q+4)>1 || u64(q+8)>32ull*1024*1024 ||
           u64(q+16)>64ull*1024*1024 || u32(q+24)==0 || u32(q+24)>1048576) {
            header(s,r); return S09_HEADER;
        }
        s.input_limit=u64(q+8); s.output_limit=u64(q+16); s.step_limit=u32(q+24);
        std::memset(s.arena,0,S09_ARENA);
        s.z.zalloc=allocate; s.z.zfree=release; s.z.opaque=&s;
        s.zcode=inflateInit2(&s.z,u32(q+4)==0 ? -15 : 15);
        s.initialized=s.zcode==Z_OK; s.code=s.initialized?S09_MORE:S09_MEMORY;
        header(s,r); return S09_HEADER;
    }
    if(op!=1 || n<16 || n-16>S09_CHUNK || u32(q+4)>S09_CHUNK ||
       u32(q+8)>1 || u32(q+12)!=0) {
        s.code=S09_ARGUMENT; header(s,r); return S09_HEADER;
    }
    const uint32_t supplied=n-16;
    if(!s.initialized || s.code<0) { header(s,r); return S09_HEADER; }
    if(s.ended) { if(supplied) s.code=S09_TRAILING; header(s,r); return S09_HEADER; }
    if(s.steps>=s.step_limit) { s.code=S09_STEP_LIMIT; header(s,r); return S09_HEADER; }
    if(supplied>s.input_limit-s.total_in) { s.code=S09_INPUT_LIMIT; header(s,r); return S09_HEADER; }
    // Grant only the remaining output budget BEFORE invoking the decoder. A
    // zero-output call can consume an end marker, never a speculative byte.
    const auto grant=static_cast<uint32_t>(std::min<uint64_t>(u32(q+4),s.output_limit-s.total_out));
    s.z.next_in=const_cast<Bytef*>(q+16); s.z.avail_in=supplied;
    s.z.next_out=r+S09_HEADER; s.z.avail_out=grant; ++s.steps;
    s.zcode=inflate(&s.z,Z_NO_FLUSH);
    const uint32_t used=supplied-s.z.avail_in, made=grant-s.z.avail_out;
    s.total_in+=used; s.total_out+=made;
    s.crc=crc32(s.crc,r+S09_HEADER,made);
    // Do not retain pointers into Godot/caller-owned temporary buffers.
    s.z.next_in=nullptr; s.z.next_out=nullptr; s.z.avail_in=0; s.z.avail_out=0;
    if(s.zcode==Z_STREAM_END) {
        s.ended=true; s.code=used==supplied ? S09_END:S09_TRAILING;
    } else if(s.zcode==Z_MEM_ERROR) s.code=S09_MEMORY;
    else if(s.zcode!=Z_OK && s.zcode!=Z_BUF_ERROR) s.code=S09_MALFORMED;
    else if(!used && !made) {
        s.code=(grant==0)?S09_OUTPUT_LIMIT:(u32(q+8)?S09_TRUNCATED:S09_NO_PROGRESS);
    } else s.code=S09_MORE;
    header(s,r,used,made,supplied,grant);
    return S09_HEADER+made;
}
