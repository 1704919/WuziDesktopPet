# Visual Studio x64 Native Tools command prompt. Run nmake in this directory.
V=s09\vendor
T=$(V)\libtheora
O=..\..\godot\native
ZLIB=$(V)\adler32.c $(V)\crc32.c $(V)\inffast.c $(V)\inflate.c $(V)\inftrees.c $(V)\zutil.c
THEORA=$(T)\bitpack.c $(T)\decinfo.c $(T)\decode.c $(T)\dequant.c $(T)\fragment.c $(T)\huffdec.c $(T)\idct.c $(T)\info.c $(T)\internal.c $(T)\quant.c $(T)\state.c
OBJECTS=adler32.obj crc32.obj inffast.obj inflate.obj inftrees.obj zutil.obj bitpack.obj decinfo.obj decode.obj dequant.obj fragment.obj huffdec.obj idct.obj info.obj internal.obj quant.obj state.obj
NATIVE=s09\bounded_inflate.cpp s09\media_native.cpp s09\transaction_fs.cpp s09\extension.cpp

all:
	cl /nologo /O2 /MT /W4 /DZ_SOLO /DNO_GZIP /I$(V) /c $(ZLIB)
	cl /nologo /O2 /MT /W3 /D_CRT_SECURE_NO_WARNINGS /I$(T) /I$(V)\libogg /c $(THEORA)
	cl /nologo /std:c++17 /EHsc /O2 /MT /W4 /DWUZI_S09_STRICT_THEORA /I$(T) /I$(V)\libogg /LD $(NATIVE) $(OBJECTS) /Fe:$(O)\wuzi_s09.dll /link /INCREMENTAL:NO /Brepro /IMPLIB:wuzi_s09.lib
	cl /nologo /std:c++17 /EHsc /O2 /MT /W4 /DUNICODE /D_UNICODE window_helper.cpp /Fe:$(O)\wuzi_window_helper.exe /link ole32.lib user32.lib /Brepro
