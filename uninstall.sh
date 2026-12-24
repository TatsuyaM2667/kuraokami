#!/bin/sh
PREFIX=${PREFIX:-$HOME/.local}
if [ "$(uname)" = Darwin ]; then
	APP="${APPDIR:-$HOME/Applications}/kuraokami.app"
	rm -f "$PREFIX/bin/kuraokami" "$APP/Contents/MacOS/kuraokami" "$APP/Contents/Info.plist" "$APP/Contents/Resources/kuraokami.icns" "$APP/Contents/_CodeSignature/CodeResources"
	rmdir "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/_CodeSignature" "$APP/Contents" "$APP" 2>/dev/null
	echo "removed kuraokami from $APP and $PREFIX"
	exit 0
fi
rm -f "$PREFIX/bin/kuraokami" "$PREFIX/share/applications/kuraokami.desktop" "$PREFIX/share/applications/kuraokami-quick.desktop" "$PREFIX/share/icons/hicolor/scalable/apps/kuraokami.svg"
echo "removed kuraokami from $PREFIX"
