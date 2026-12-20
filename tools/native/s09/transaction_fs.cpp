// Application-owned Windows filesystem primitives. No package code is loaded.
// These are NOT a filesystem sandbox. GDScript supplies fixed user:// paths.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <string>
#include <cstring>
#include <new>
#include "transaction_fs.h"
namespace {
struct State { HANDLE lock=INVALID_HANDLE_VALUE; ~State(){if(lock!=INVALID_HANDLE_VALUE) CloseHandle(lock);} };
struct Handle { HANDLE h=INVALID_HANDLE_VALUE; ~Handle(){if(h!=INVALID_HANDLE_VALUE) CloseHandle(h);} };
bool plain(HANDLE h, BY_HANDLE_FILE_INFORMATION &i) {
    return GetFileInformationByHandle(h,&i) && !(i.dwFileAttributes&FILE_ATTRIBUTE_REPARSE_POINT) &&
        ((i.dwFileAttributes&FILE_ATTRIBUTE_DIRECTORY) || i.nNumberOfLinks==1);
}
bool final_path(HANDLE h,std::wstring &out) {
    wchar_t buf[4096]; DWORD n=GetFinalPathNameByHandleW(h,buf,4096,FILE_NAME_NORMALIZED|VOLUME_NAME_DOS);
    if(!n || n>=4096) return false;
    out.assign(buf,n); return true;
}
HANDLE inspect(const std::wstring &p) {
    return CreateFileW(p.c_str(),FILE_READ_ATTRIBUTES,FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE,
        nullptr,OPEN_EXISTING,FILE_FLAG_BACKUP_SEMANTICS|FILE_FLAG_OPEN_REPARSE_POINT,nullptr);
}
bool decode(const uint8_t *p,uint32_t n,std::wstring &out) {
    if(!n || n>2048) return false;
    int count=MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,reinterpret_cast<const char*>(p),n,nullptr,0);
    if(!count) return false;
    out.resize(count); MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,reinterpret_cast<const char*>(p),n,&out[0],count);
    for(auto &c:out) if(c==L'/') c=L'\\';
    // Only local absolute paths supplied by the application; no NT/UNC paths.
    return out.size()>3 && out[1]==L':' && out[2]==L'\\' && out.find(L'\0')==std::wstring::npos;
}
}
void *s10_fs_create(){return new(std::nothrow) State;}
void s10_fs_destroy(void *s){delete static_cast<State*>(s);}
uint32_t s10_fs_exchange(void *s,const uint8_t *q,uint32_t n,uint8_t *r) {
    std::memset(r,0,64); int32_t status=-1; DWORD error=ERROR_INVALID_PARAMETER;
    do {
        if(!s || n<13 || n>4096) break;
        uint32_t op=0,len=0; std::memcpy(&op,q+4,4);std::memcpy(&len,q+8,4);
        if(len>n-12) break;
        std::wstring a,b; if(!decode(q+12,len,a)) break;
        auto &state=*static_cast<State*>(s);
        if(op==1) { // Exclusive store lock; released automatically after process death.
            if(state.lock!=INVALID_HANDLE_VALUE) break;
            state.lock=CreateFileW(a.c_str(),GENERIC_READ|GENERIC_WRITE,0,nullptr,OPEN_ALWAYS,
                FILE_ATTRIBUTE_NORMAL|FILE_FLAG_OPEN_REPARSE_POINT,nullptr);
            BY_HANDLE_FILE_INFORMATION i{};
            if(state.lock==INVALID_HANDLE_VALUE){error=GetLastError();break;}
            if(!plain(state.lock,i) || (i.dwFileAttributes&FILE_ATTRIBUTE_DIRECTORY)){
                CloseHandle(state.lock);state.lock=INVALID_HANDLE_VALUE;error=ERROR_ACCESS_DENIED;break;
            }
            status=1;error=0;break;
        }
        Handle src;src.h=inspect(a);BY_HANDLE_FILE_INFORMATION si{};
        if(src.h==INVALID_HANDLE_VALUE){error=GetLastError();break;}
        if(!plain(src.h,si)){error=ERROR_ACCESS_DENIED;break;}
        if(op==3){status=1;error=0;std::memcpy(r+8,&si.dwFileAttributes,4);break;}
        if(op!=2 || !decode(q+12+len,n-12-len,b)) break;
        auto slash=b.find_last_of(L'\\');
        std::wstring leaf=b.substr(slash+1),parent=b.substr(0,slash);
        if(leaf.empty() || leaf==L"." || leaf==L".." || leaf.find_first_of(L":/*?\"<>|")!=std::wstring::npos) break;
        Handle dst;dst.h=inspect(parent);BY_HANDLE_FILE_INFORMATION di{};
        if(dst.h==INVALID_HANDLE_VALUE){error=GetLastError();break;}
        if(!plain(dst.h,di) || !(di.dwFileAttributes&FILE_ATTRIBUTE_DIRECTORY)){error=ERROR_ACCESS_DENIED;break;}
        if(si.dwVolumeSerialNumber!=di.dwVolumeSerialNumber){error=ERROR_NOT_SAME_DEVICE;break;}
        std::wstring physical_a,physical_parent;
        if(!final_path(src.h,physical_a) || !final_path(dst.h,physical_parent)){error=GetLastError();break;}
        // Resolve the existing parent through a handle. Packaged-host Roaming
        // redirection can make logical same-parent MoveFileEx report cross-volume.
        // Do not fall back to copy+delete or replace an existing destination.
        std::wstring physical_b=physical_parent+L"\\"+leaf;
        if(!MoveFileExW(physical_a.c_str(),physical_b.c_str(),MOVEFILE_WRITE_THROUGH)){error=GetLastError();break;}
        Handle moved;moved.h=inspect(physical_b);BY_HANDLE_FILE_INFORMATION mi{};
        if(moved.h==INVALID_HANDLE_VALUE || !plain(moved.h,mi) || mi.dwVolumeSerialNumber!=si.dwVolumeSerialNumber ||
            mi.nFileIndexHigh!=si.nFileIndexHigh || mi.nFileIndexLow!=si.nFileIndexLow){error=ERROR_FILE_INVALID;break;}
        status=1;error=0;
    } while(false);
    std::memcpy(r,&status,4);std::memcpy(r+4,&error,4);return 64;
}
