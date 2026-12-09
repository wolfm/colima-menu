#!/bin/sh
set -e
cd "$(dirname "$0")"
app=build/ColimaMenu.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -O -o "$app/Contents/MacOS/ColimaMenu" main.swift
cp Info.plist "$app/Contents/"
cp llama.png "$app/Contents/Resources/"
codesign --force --sign - "$app"
echo "Built $app"
