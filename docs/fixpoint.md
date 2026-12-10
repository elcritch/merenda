# Fixpoint

Fixpoint is Merenda's Hacker News reader. From the repository root, install
dependencies and build the standalone app.

```sh
atlas install -tuk
nim c apps/fixpoint/fixpoint.nim
```

Fixpoint embeds `apps/fixpoint/fixpoint-icon.png` through the same NimKit
application icon API as Kosmo. The PNG also supplies the platform icon files.

## macOS app bundle

Build the standalone app first, then use the Atlas checkout of IconBundler to
build the Finder icon and place the executable in a local app bundle.

```sh
mkdir -p build/fixpoint-icon build/Fixpoint.app
nim c --skipParentCfg --out:build/iconbundler deps/iconbundler/src/iconbundler.nim
cp apps/fixpoint/fixpoint-icon.png build/fixpoint-icon/
./build/iconbundler fixpoint apps/fixpoint/fixpoint build/fixpoint-icon/fixpoint-icon.png \
  --name Fixpoint --bundle-id io.github.elcritch.fixpoint --out build/Fixpoint.app
codesign --force --sign - build/Fixpoint.app
```

## Windows executable icon

Compile the resource script with MinGW's `windres` from the directory that
contains `fixpoint.ico`, then link the compiled resource as in Kosmo's Windows
build.

```powershell
New-Item -ItemType Directory -Force build | Out-Null
Push-Location apps/fixpoint
windres fixpoint.rc -O coff -o ../../build/fixpoint.res
Pop-Location
nim c --cc:gcc --app:gui --passL:build/fixpoint.res --out:build/fixpoint.exe apps/fixpoint/fixpoint.nim
```
