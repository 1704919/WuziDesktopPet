#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include "media_native.h"
#include "vendor/libtheora/theora/theoradec.h"
// Diagnostic only: even this internal EOF field is not a validity contract.
// huffdec.c deliberately pads exhausted DCT input without setting it.
extern "C" {
#include "decint.h"
}
#include <cstring>
#include <new>
#include <string>

namespace {
uint32_t u32(const uint8_t *p) { uint32_t v; std::memcpy(&v,p,4); return v; }
int64_t i64(const uint8_t *p) { int64_t v; std::memcpy(&v,p,8); return v; }
void p32(uint8_t *p,uint32_t v) { std::memcpy(p,&v,4); }
void p64(uint8_t *p,uint64_t v) { std::memcpy(p,&v,8); }
struct Video {
    th_info info{}; th_comment comment{}; th_setup_info *setup=nullptr;
    th_dec_ctx *decoder=nullptr; int code=0; uint32_t headers=0,frames=0;
    uint64_t bytes=0; bool frame_attempted=false;
    HANDLE locked_file=INVALID_HANDLE_VALUE;
    Video() { th_info_init(&info); th_comment_init(&comment); }
    ~Video() { if(decoder) th_decode_free(decoder); if(setup) th_setup_free(setup);
               th_comment_clear(&comment); th_info_clear(&info);
               if(locked_file!=INVALID_HANDLE_VALUE) CloseHandle(locked_file); }
};
}
void *s09_theora_create() { return new(std::nothrow) Video; }
void s09_theora_destroy(void *p) { delete static_cast<Video*>(p); }
uint32_t s09_theora_exchange(void *p,const uint8_t *q,uint32_t n,uint8_t *r) {
    auto &v=*static_cast<Video*>(p);
    if(n==4 && u32(q)==4) { v.~Video(); new(&v) Video; }
    else if(n>=16 && n<=262144+16 && u32(q)==5 && v.code>=0) {
        ogg_packet packet{}; packet.packet=const_cast<uint8_t*>(q+16); packet.bytes=n-16;
        packet.b_o_s=v.headers==0; packet.e_o_s=u32(q+4)!=0;
        packet.granulepos=i64(q+8); packet.packetno=v.headers+v.frames;
        if(uint64_t(packet.bytes)>16ull*1024*1024-v.bytes) v.code=-38;
        else if(v.headers<3) {
            if(packet.bytes>65536 || th_decode_headerin(&v.info,&v.comment,&v.setup,&packet)<=0) v.code=-30;
            else {
                ++v.headers;
                const auto &i=v.info;
                if(!i.frame_width || !i.frame_height || i.frame_width>2048 || i.frame_height>2048 ||
                   uint64_t(i.frame_width)*i.frame_height>2097152 || i.pic_width!=i.frame_width ||
                   i.pic_height!=i.frame_height || i.pic_x || i.pic_y || (i.pic_width&1) ||
                   i.pixel_fmt!=TH_PF_420 || !i.fps_denominator || i.fps_numerator<i.fps_denominator ||
                   uint64_t(i.fps_numerator)>60ull*i.fps_denominator) v.code=-31;
                else if(v.headers==3) {
                    v.decoder=th_decode_alloc(&v.info,v.setup);
                    th_setup_free(v.setup); v.setup=nullptr;
                    if(!v.decoder) v.code=-32;
                    else { int pp=0; th_decode_ctl(v.decoder,TH_DECCTL_SET_PPLEVEL,&pp,sizeof(pp)); }
                }
            }
        } else if(v.frames>=600 || uint64_t(v.frames+1)*v.info.fps_denominator>10ull*v.info.fps_numerator) v.code=-33;
        else if(uint64_t(v.frames+1)*v.info.frame_width*v.info.frame_height>64ull*1024*1024) v.code=-39;
        else if(v.frames==0 && th_packet_iskeyframe(&packet)!=1) v.code=-34;
        else {
            ogg_int64_t granule=-1;
            v.frame_attempted=true;
            const int code=th_decode_packetin(v.decoder,&packet,&granule);
            if(code!=0 && code!=TH_DUPFRAME) v.code=-35;
            else {
                ++v.frames;
                if(packet.granulepos>=0 && (th_granule_frame(v.decoder,packet.granulepos)!=v.frames-1 ||
                                          packet.granulepos!=granule)) v.code=-36;
            }
        }
        v.bytes+=n-16;
    } else if(v.code>=0) v.code=-37;
    std::memset(r,0,64); p32(r,v.code); p64(r+16,v.bytes); p64(r+24,v.frames);
#ifdef WUZI_S09_STRICT_THEORA
    p32(r+4,0x53303953); // Validation build marker. Never infer mode from success.
#endif
    p32(r+32,v.info.pic_width); p32(r+36,v.info.pic_height); p32(r+40,v.headers);
    p32(r+44,v.info.fps_numerator); p32(r+48,v.info.fps_denominator);
    if(v.decoder && v.frame_attempted) {
        p32(r+52,v.decoder->opb.eof);
        p32(r+56,v.decoder->opb.bits);
#ifdef WUZI_S09_STRICT_THEORA
        p32(r+8,static_cast<uint32_t>(v.decoder->opb.s09_used));
        p32(r+12,static_cast<uint32_t>(v.decoder->opb.s09_total));
        p32(r+60,v.decoder->opb.s09_error);
#endif
    }
    return 64;
}

// Application-owned media helpers: Ogg polynomial CRC and a read-only handle
// denying write/delete while the exact file is validated and read by Godot.
// This is not a filesystem sandbox. The caller still checks the trusted root.
uint32_t s09_media_aux_exchange(void *p,const uint8_t *q,uint32_t n,uint8_t *r) {
    auto &v=*static_cast<Video*>(p);
    std::memset(r,0,64); int code=-50;
    if(n>=8 && n<=16384+8 && u32(q)==6) {
        uint32_t crc=u32(q+4);
        for(uint32_t i=8;i<n;++i) {
            crc^=uint32_t(q[i])<<24;
            for(int j=0;j<8;++j) crc=(crc<<1)^((crc&0x80000000u)?0x04c11db7u:0);
        }
        p32(r+32,crc); code=1;
    } else if(n>4 && n<=4096 && u32(q)==7 && v.locked_file==INVALID_HANDLE_VALUE) {
        int length=MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,
            reinterpret_cast<const char*>(q+4),n-4,nullptr,0);
        if(length) {
            std::wstring path(length,L'\0');
            MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,
                reinterpret_cast<const char*>(q+4),n-4,path.data(),length);
            if(path.size()>=3 && path[1]==L':' && path.find(L'\0')==std::wstring::npos) {
                v.locked_file=CreateFileW(path.c_str(),GENERIC_READ,FILE_SHARE_READ,
                    nullptr,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,nullptr);
                LARGE_INTEGER size{};
                if(v.locked_file!=INVALID_HANDLE_VALUE && GetFileSizeEx(v.locked_file,&size) &&
                   size.QuadPart>0 && size.QuadPart<=16ll*1024*1024) {
                    code=1; p64(r+16,size.QuadPart);
                }
            }
        }
    }
    p32(r,code); return 64;
}

uint32_t s09_run_worker(const uint8_t *q,uint32_t n,uint8_t *r) {
    std::memset(r,0,64);
    int code=-110; DWORD error=0,exit_code=0; uint64_t cpu=0,peak=0;
    const uint64_t start=GetTickCount64();
    HANDLE job=nullptr; PROCESS_INFORMATION process{};
    do {
        if(n<17 || n>4096 || u32(q)!=3 || !u32(q+4) || u32(q+4)>10000 ||
           !u32(q+8) || u32(q+8)>30000 || !u32(q+12) || u32(q+12)>384) break;
        const int chars=MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,reinterpret_cast<const char*>(q+16),n-16,nullptr,0);
        if(!chars) break;
        std::wstring root(chars,L'\0');
        MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,reinterpret_cast<const char*>(q+16),n-16,root.data(),chars);
        if(root.find(L'"')!=std::wstring::npos || root.find(L'\0')!=std::wstring::npos || root.size()<3 || root[1]!=L':') break;
        wchar_t module_path[32768];
        const DWORD length=GetModuleFileNameW(nullptr,module_path,32768);
        if(!length || length>=32768) break;
        // Only restart the current application, never a path from the archive.
        const std::wstring exe(module_path,length);
        std::wstring command=L"\""+exe+L"\" --position -20000,-20000 --resolution 64x64 --audio-driver Dummy --rendering-method gl_compatibility --log-file \""+root+L"/worker.engine.log\" -- --s09-work \""+root+L"\"";
        job=CreateJobObjectW(nullptr,nullptr); if(!job) break;
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
        limits.BasicLimitInformation.LimitFlags=JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE|JOB_OBJECT_LIMIT_PROCESS_MEMORY|
            JOB_OBJECT_LIMIT_JOB_MEMORY|JOB_OBJECT_LIMIT_PROCESS_TIME|JOB_OBJECT_LIMIT_ACTIVE_PROCESS;
        limits.BasicLimitInformation.PerProcessUserTimeLimit.QuadPart=uint64_t(u32(q+4))*10000;
        limits.BasicLimitInformation.ActiveProcessLimit=1;
        limits.ProcessMemoryLimit=limits.JobMemoryLimit=SIZE_T(u32(q+12))*1024*1024;
        if(!SetInformationJobObject(job,JobObjectExtendedLimitInformation,&limits,sizeof(limits))) break;
        STARTUPINFOW startup{}; startup.cb=sizeof(startup); startup.dwFlags=STARTF_USESHOWWINDOW; startup.wShowWindow=SW_SHOWNOACTIVATE;
        if(!CreateProcessW(exe.c_str(),command.data(),nullptr,nullptr,FALSE,CREATE_SUSPENDED|CREATE_NO_WINDOW,
                           nullptr,nullptr,&startup,&process)) break;
        if(!AssignProcessToJobObject(job,process.hProcess)) break;
        if(ResumeThread(process.hThread)==DWORD(-1)) break;
        // Windows checks Job CPU time only periodically. Also account in the
        // native parent every 10 ms; this is independent of the Godot loop and
        // remains effective if decoder code blocks. Scheduling may overshoot
        // the sampled threshold; the wall deadline is a separate backstop.
        for(;;) {
            const DWORD wait=WaitForSingleObject(process.hProcess,10);
            if(wait==WAIT_OBJECT_0) { code=0; break; }
            if(wait!=WAIT_TIMEOUT) { code=-112; break; }
            JOBOBJECT_BASIC_ACCOUNTING_INFORMATION usage{};
            if(!QueryInformationJobObject(job,JobObjectBasicAccountingInformation,&usage,sizeof(usage),nullptr)) {
                code=-117; break;
            }
            if(uint64_t(usage.TotalUserTime.QuadPart)>=uint64_t(u32(q+4))*10000) { code=-116; break; }
            if(GetTickCount64()-start>=u32(q+8)) { code=-111; break; }
        }
        if(code<0) TerminateJobObject(job,static_cast<UINT>(-code));
        if(WaitForSingleObject(process.hProcess,5000)!=WAIT_OBJECT_0) { code=-113; break; }
        GetExitCodeProcess(process.hProcess,&exit_code);
        if(code==0) code=exit_code==0?1:-114;
        JOBOBJECT_BASIC_ACCOUNTING_INFORMATION accounting{};
        if(QueryInformationJobObject(job,JobObjectBasicAccountingInformation,&accounting,sizeof(accounting),nullptr))
            cpu=accounting.TotalUserTime.QuadPart+accounting.TotalKernelTime.QuadPart;
        if(QueryInformationJobObject(job,JobObjectExtendedLimitInformation,&limits,sizeof(limits),nullptr)) peak=limits.PeakJobMemoryUsed;
    } while(false);
    if(code==-110) error=GetLastError();
    if(process.hProcess) {
        if(WaitForSingleObject(process.hProcess,0)!=WAIT_OBJECT_0) { TerminateProcess(process.hProcess,115); WaitForSingleObject(process.hProcess,5000); }
        CloseHandle(process.hProcess);
    }
    if(process.hThread) CloseHandle(process.hThread);
    if(job) CloseHandle(job);
    p32(r,code); p32(r+4,exit_code); p32(r+8,error); p32(r+12,process.dwProcessId);
    p64(r+16,cpu); p64(r+24,peak); p64(r+32,GetTickCount64()-start);
    return 64;
}
