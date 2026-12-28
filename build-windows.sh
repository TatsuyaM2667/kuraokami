#!/bin/sh
# Build kuraokami for Windows (x86_64). Runs on Linux, macOS and Windows (Git Bash): zig is the C compiler
# and the linker, so Visual Studio is not needed.
# Needs: odin, zig, curl, tar, unzip. FreeType (source) and SDL3 (official DLL) are downloaded and checked.
#   ./build-windows.sh         -> build/kuraokami-windows-x64/ (copy it anywhere and run kuraokami.exe)
#   ./build-windows.sh test    -> build/windows/tests.exe
set -e
cd "$(dirname "$0")"
MODE=${1:-release}
ZIG=${ZIG:-zig}
FT=2.14.3
FT_SHA=36bc4f1cc413335368ee656c42afca65c5a3987e8768cc28cf11ba775e785a5f
SDL=3.4.22
SDL_SHA=8e2abf2c6a0d91593b1cc9af6da5368f916da7fc8defae1bb1921247ba30954b
B=build/windows
CC="$ZIG cc -target x86_64-windows-gnu -O2 -g0 -ffunction-sections -fdata-sections"
mkdir -p $B/obj

fetch() { # fetch <url> <sha256> <file> <dir>
	[ -f "$B/$3.done" ] && return
	echo "downloading $3"
	curl -fL --connect-timeout 10 --retry 5 -sS -o "$B/$3" "$1"
	sum=$( (sha256sum "$B/$3" 2>/dev/null || shasum -a 256 "$B/$3") | cut -d' ' -f1)
	[ "$sum" = "$2" ] || { echo "$3: wrong checksum $sum"; rm -f "$B/$3"; exit 1; }
	case "$3" in *.zip) unzip -qo "$B/$3" -d $B ;; *) (cd $B && tar xf "$3") ;; esac
	touch "$B/$3.done" # an extraction that was interrupted starts over
}
fetch "https://download.savannah.gnu.org/releases/freetype/freetype-$FT.tar.xz" $FT_SHA freetype-$FT.tar.xz freetype-$FT
fetch "https://github.com/libsdl-org/SDL/releases/download/release-$SDL/SDL3-devel-$SDL-VC.zip" $SDL_SHA SDL3-devel-$SDL-VC.zip SDL3-$SDL
SDLDIR=$B/SDL3-$SDL/lib/x64

if [ ! -f $B/obj/done-$FT ] || [ -n "$(find third_party/kbts/src -type f -newer $B/obj/done-$FT)" ]; then
	echo "compiling FreeType $FT and kb_text_shape"
	for f in base/ftsystem base/ftinit base/ftdebug base/ftbase base/ftbitmap base/ftmm truetype/truetype cff/cff \
		sfnt/sfnt smooth/smooth autofit/autofit pshinter/pshinter psaux/psaux psnames/psnames gzip/ftgzip; do
		$CC -DFT2_BUILD_LIBRARY -DFT_CONFIG_MODULES_H='<ftmodule.h>' -Ipackaging/windows -I$B/freetype-$FT/include \
			-c $B/freetype-$FT/src/$f.c -o "$B/obj/$(basename $f).obj"
	done
	$CC -c third_party/kbts/src/kb_text_shape.c -o $B/obj/kb_text_shape.obj
	# Every compiler that emits floating point expects this symbol from Microsoft's C library.
	echo 'int _fltused = 0x9875;' > $B/fltused.c
	$CC -c $B/fltused.c -o $B/obj/fltused.obj
	touch $B/obj/done-$FT
fi

link() { # link <object> <program> <subsystem>
	$CC -municode -s -o "$2" "$1" $B/obj/*.obj $B/kuraokami.res $SDLDIR/SDL3.lib \
		-lkernel32 -luser32 -lshell32 -ladvapi32 -lbcrypt -lntdll -lole32 -lgdi32 -lws2_32 -luserenv -lwinmm -lapi-ms-win-core-synch-l1-2-0 \
		-Wl,--gc-sections -Wl,--subsystem,"$3"
}
(cd packaging/windows && $ZIG rc -- kuraokami.rc ../../$B/kuraokami.res)
DEFS="-target:windows_amd64 -use-single-module -source-code-locations:filename -define:COMPRESS_OUTPUT_ALLOCATE_MAX=268435456"
if [ "$MODE" = test ]; then
	odin test src -build-mode:obj -out:$B/tests.obj $DEFS -define:ODIN_TEST_FANCY=false
	link $B/tests.obj $B/tests.exe console
	cp $SDLDIR/SDL3.dll $B/
	echo "built $B/tests.exe"
	exit
fi
odin build src -build-mode:obj -out:$B/kuraokami.obj -o:speed $DEFS
OUT=build/kuraokami-windows-x64
mkdir -p $OUT
link $B/kuraokami.obj $OUT/kuraokami.exe windows
# A program without a console cannot answer in a shell (`kuraokami ctl ...`): kuraokami.com, a few KB, has one,
# starts the .exe and waits. Shells look for .com first.
odin build packaging/windows/console -build-mode:obj -out:$B/console.obj -o:size -target:windows_amd64 -use-single-module \
	-no-crt -no-thread-local -default-to-nil-allocator -disable-assert -no-type-assert -source-code-locations:none
$CC -nostdlib -s -o $OUT/kuraokami.com $B/console.obj $B/obj/fltused.obj -lkernel32 -lbcrypt -Wl,-e,mainCRTStartup -Wl,--gc-sections -Wl,--subsystem,console
cp $SDLDIR/SDL3.dll LICENSE $OUT/
# FreeType's licence asks for this line in anything that ships it.
echo "Portions of this software are copyright (c) 2026 The FreeType Project (https://freetype.org). All rights reserved." > $OUT/THIRD-PARTY.txt
echo "built $OUT ($(du -sh $OUT | cut -f1))"
