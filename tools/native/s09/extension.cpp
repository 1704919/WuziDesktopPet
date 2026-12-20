// Minimal Godot 4.7 x86_64 C ABI binding. No godot-cpp/runtime dependency.
// Only application code instantiates this Object; callers must free() it.
#include "vendor/gdextension_interface.h"
#include "bounded_inflate.h"
#include "media_native.h"
#include "transaction_fs.h"
#include <cstring>
#include <new>

namespace {
GDExtensionClassLibraryPtr library;
#define API(type,name) GDExtensionInterface##type name;
API(StringNameNewWithLatin1Chars,sn_new)
API(VariantGetPtrDestructor,dtor)
API(VariantGetPtrConstructor,ctor)
API(VariantGetPtrBuiltinMethod,builtin)
API(GetVariantFromTypeConstructor,from)
API(GetVariantToTypeConstructor,to)
API(VariantGetType,vtype)
API(VariantNewNil,nil)
API(PackedByteArrayOperatorIndex,bytes)
API(PackedByteArrayOperatorIndexConst,cbytes)
API(ClassdbConstructObject3,construct)
API(ObjectSetInstance,set_instance)
API(ClassdbRegisterExtensionClass6,register_class)
API(ClassdbUnregisterExtensionClass,unregister_class)
API(ClassdbRegisterExtensionClassMethod,register_method)
API(ClassdbGetMethodBind,method_bind)
API(ObjectMethodBindPtrcall,method_call)
#undef API
// From the checked Godot 4.7 float_64 extension API dump: StringName=8,
// String=8, PackedByteArray=16, Variant=24; never treat these as C++ objects.
struct alignas(8) Name {
    uint8_t data[8];
    explicit Name(const char *s) { sn_new(data,s,false); }
    ~Name() { dtor(GDEXTENSION_VARIANT_TYPE_STRING_NAME)(data); }
};
GDExtensionPtrBuiltInMethod size_method,resize_method;
GDExtensionPtrConstructor pba_new;
GDExtensionPtrDestructor pba_free;
struct Instance {
    void *inflate=s09_create(), *video=s09_theora_create(), *fs=s10_fs_create();
    ~Instance() { s09_destroy(inflate); s09_theora_destroy(video); s10_fs_destroy(fs); }
};
GDExtensionObjectPtr create(void*,GDExtensionBool notify) {
    auto *s=new(std::nothrow) Instance;
    if(!s || !s->inflate || !s->video || !s->fs) { delete s; return nullptr; }
    Name parent("Object"),name("S09BoundedInflate");
    auto object=construct(parent.data); set_instance(object,name.data,s);
    if(notify) {
        Name method("notification"); int64_t what=0; GDExtensionBool reverse=false;
        GDExtensionConstTypePtr args[]={&what,&reverse};
        method_call(method_bind(parent.data,method.data,4023243586),object,args,nullptr);
    }
    return object;
}
void destroy(void*,void *s) { delete static_cast<Instance*>(s); }
void exchange(void*,void *s,const GDExtensionConstVariantPtr *args,
              GDExtensionInt count,GDExtensionVariantPtr result,GDExtensionCallError *error) {
    error->error=GDEXTENSION_CALL_OK;
    if(count!=1 || vtype(args[0])!=GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY) {
        nil(result); error->error=GDEXTENSION_CALL_ERROR_INVALID_ARGUMENT; return;
    }
    alignas(8) uint8_t input[16],output[16];
    to(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY)(input,const_cast<void*>(args[0]));
    int64_t size=0; size_method(input,nullptr,&size,0);
    uint8_t response[S09_HEADER+S09_CHUNK]; uint32_t length;
    auto &state=*static_cast<Instance*>(s);
    const uint8_t *q=size>=4?cbytes(input,0):nullptr;
    uint32_t op=0; if(q) std::memcpy(&op,q,4);
    if(op==8 && size<=4096) length=s10_fs_exchange(state.fs,q,static_cast<uint32_t>(size),response);
    else if(op==3 && size<=4096) length=s09_run_worker(q,static_cast<uint32_t>(size),response);
    else if((op==6 || op==7) && size<=16392) length=s09_media_aux_exchange(state.video,q,static_cast<uint32_t>(size),response);
    else if((op==4 || op==5) && size<=262160) length=s09_theora_exchange(state.video,q,static_cast<uint32_t>(size),response);
    else if(size<4 || size>S09_CHUNK+32) length=s09_exchange(state.inflate,nullptr,0,response);
    else length=s09_exchange(state.inflate,q,static_cast<uint32_t>(size),response);
    pba_new(output,nullptr);
    int64_t output_size=length,resize_error=0; GDExtensionConstTypePtr a[]={&output_size};
    resize_method(output,a,&resize_error,1);
    if(resize_error==0) std::memcpy(bytes(output,0),response,length);
    from(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY)(result,output);
    pba_free(input); pba_free(output);
}
void initialize(void*,GDExtensionInitializationLevel level) {
    if(level!=GDEXTENSION_INITIALIZATION_SCENE) return;
    Name name("S09BoundedInflate"),parent("Object"),method("exchange"),empty("");
    Name size_name("size"),resize_name("resize");
    size_method=builtin(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY,size_name.data,3173160232);
    resize_method=builtin(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY,resize_name.data,848867239);
    pba_new=ctor(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY,0);
    pba_free=dtor(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY);
    GDExtensionClassCreationInfo6 info{}; info.is_exposed=true;
    info.create_instance_func=create; info.free_instance_func=destroy;
    register_class(library,name.data,parent.data,&info);
    alignas(8) uint8_t empty_string[8]; ctor(GDEXTENSION_VARIANT_TYPE_STRING,0)(empty_string,nullptr);
    GDExtensionPropertyInfo ret{}; ret.type=GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY;
    ret.name=empty.data; ret.class_name=empty.data; ret.hint_string=empty_string;
    GDExtensionClassMethodInfo mi{}; mi.name=method.data; mi.call_func=exchange;
    mi.method_flags=GDEXTENSION_METHOD_FLAG_NORMAL|GDEXTENSION_METHOD_FLAG_VARARG;
    mi.has_return_value=true; mi.return_value_info=&ret;
    register_method(library,name.data,&mi);
    dtor(GDEXTENSION_VARIANT_TYPE_STRING)(empty_string);
}
void deinitialize(void*,GDExtensionInitializationLevel level) {
    if(level==GDEXTENSION_INITIALIZATION_SCENE) { Name n("S09BoundedInflate"); unregister_class(library,n.data); }
}
}
extern "C" __declspec(dllexport) GDExtensionBool s09_init(
    GDExtensionInterfaceGetProcAddress get,GDExtensionClassLibraryPtr lib,GDExtensionInitialization *init) {
    library=lib;
#define LOAD(type,name,key) name=reinterpret_cast<GDExtensionInterface##type>(get(key)); if(!name) return false;
    LOAD(StringNameNewWithLatin1Chars,sn_new,"string_name_new_with_latin1_chars")
    LOAD(VariantGetPtrDestructor,dtor,"variant_get_ptr_destructor")
    LOAD(VariantGetPtrConstructor,ctor,"variant_get_ptr_constructor")
    LOAD(VariantGetPtrBuiltinMethod,builtin,"variant_get_ptr_builtin_method")
    LOAD(GetVariantFromTypeConstructor,from,"get_variant_from_type_constructor")
    LOAD(GetVariantToTypeConstructor,to,"get_variant_to_type_constructor")
    LOAD(VariantGetType,vtype,"variant_get_type") LOAD(VariantNewNil,nil,"variant_new_nil")
    LOAD(PackedByteArrayOperatorIndex,bytes,"packed_byte_array_operator_index")
    LOAD(PackedByteArrayOperatorIndexConst,cbytes,"packed_byte_array_operator_index_const")
    LOAD(ClassdbConstructObject3,construct,"classdb_construct_object3")
    LOAD(ObjectSetInstance,set_instance,"object_set_instance")
    LOAD(ClassdbRegisterExtensionClass6,register_class,"classdb_register_extension_class6")
    LOAD(ClassdbUnregisterExtensionClass,unregister_class,"classdb_unregister_extension_class")
    LOAD(ClassdbRegisterExtensionClassMethod,register_method,"classdb_register_extension_class_method")
    LOAD(ClassdbGetMethodBind,method_bind,"classdb_get_method_bind")
    LOAD(ObjectMethodBindPtrcall,method_call,"object_method_bind_ptrcall")
#undef LOAD
    init->minimum_initialization_level=GDEXTENSION_INITIALIZATION_SCENE;
    init->initialize=initialize; init->deinitialize=deinitialize; init->userdata=nullptr; return true;
}
