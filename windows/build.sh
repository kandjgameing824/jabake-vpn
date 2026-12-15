#!/bin/bash
set -e
cd /home/claude/win
API=/usr/lib/mono/4.6.2-api
mcs -nostdlib -noconfig -lib:$API -r:mscorlib.dll -r:System.dll -r:System.Core.dll -r:System.Windows.Forms.dll -r:System.Drawing.dll \
  -r:System.Web.Extensions.dll -r:System.Numerics.dll -r:System.Security.dll -r:System.IO.Compression.dll -r:System.IO.Compression.FileSystem.dll \
  -target:winexe -platform:x64 -optimize+ -warn:4 -warnaserror- -out:out/JabakeVPN.exe -win32icon:res/app.ico \
  -resource:res/app.ico,app.ico -resource:res/icon-256.png,icon-256.png src/*.cs
