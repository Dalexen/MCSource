# MCSource

Native Mac and Windows apps that download Minecraft versions, show their Java source, and compile it again. Based on the approach of [FabricMC/mcsrc](https://github.com/FabricMC/mcsrc), which does the viewing part in a browser.

- Releases, snapshots, pre-releases and experimental versions, client or server
- Browse, search, and jump from a type to its file
- Edit with automatic saving, and revert any file to the original
- Compile only your edits, or the whole game, into a new jar
- Save the source to a folder of your choice

Not affiliated with FabricMC, Mojang or Microsoft. This project contains no Minecraft code: everything is downloaded from Mojang to your computer. Do not share the decompiled source or the jars you build; see the [Minecraft EULA](https://www.minecraft.net/en-us/eula).

## Download

Get the latest version from [Releases](https://github.com/Dalexen/MCSource/releases/latest).

| File | For |
| --- | --- |
| `MCSource-macOS.zip` | macOS 15 or newer. One app for Apple silicon and Intel; Liquid Glass on macOS 26 and newer |
| `MCSource-windows-x64.zip` | Windows 10 and 11 on Intel and AMD PCs |
| `MCSource-windows-arm64.zip` | Windows 11 on Arm PCs |

You also need a Java Development Kit (JDK), for example from [Adoptium](https://adoptium.net). It must be at least as new as the game's own Java: 25 for the 26.x versions, 21 for 1.20.5 to 1.21.11, 17 for older ones. A newer one works too, so 25 covers everything so far.

The apps are not signed with a paid certificate, so your system warns you the first time:

- **Mac:** open the app once, then choose **Open Anyway** in System Settings > Privacy & Security.
- **Windows:** choose **More info**, then **Run anyway**.

If you would rather not do that, build the app yourself.

## Build it yourself

Get the code first:

    git clone https://github.com/Dalexen/MCSource.git
    cd MCSource

### Mac

You need Xcode 26 or newer, on macOS 15.6 or newer.

    ./Scripts/build-app.sh
    open dist/MCSource.app

This builds one app for both kinds of Mac. You can also open `Package.swift` in Xcode and run the `MCSource` scheme. Run the tests with `swift test`.

### Windows

You need the [.NET 10 SDK](https://dotnet.microsoft.com/download). In PowerShell:

    powershell -ExecutionPolicy Bypass -File Scripts\build-windows.ps1
    dist\windows-x64\MCSource\MCSource.exe

Add `-Arch arm64` for an Arm PC. The result includes .NET, so other PCs do not need it installed. Run the tests with `dotnet test windows\MCSource.Tests`. They need a JDK.

### Making a release

Push a tag such as `v1.0.1`. GitHub Actions tests and builds everything on Intel and Arm machines for both systems, then publishes the release.

## How it works

1. Reads Mojang's version manifest plus the extra versions mcsrc lists. Supported: 1.14.4, everything from 19w36a on, and the few early versions that were never obfuscated.
2. Downloads the client or server jar and its libraries, checking each published checksum.
3. Before 26.1, applies Mojang's official names with FabricMC's Tiny Remapper. Newer jars already have real names.
4. Decompiles with Vineflower 1.12.0, the version mcsrc uses.
5. Compiles with `javac`:
   - **Compile Edits** (⌘B, Ctrl+B) compiles the files you changed and puts them into a copy of the game jar. Files that depend on a signature or constant you changed are not recompiled.
   - **Compile Everything** (⇧⌘B, Ctrl+Shift+B) compiles the whole game, which can take 15 minutes or more. A decompiler cannot restore every file perfectly; files that never compiled in the first place keep Mojang's original classes and are listed in the build panel. An error in a file you edited, or one your edit causes elsewhere, always fails the build.

Everything is stored in `~/Library/Application Support/MCSource` on a Mac and `%LOCALAPPDATA%\MCSource` on Windows. Set `MCSOURCE_HOME` to use another folder.

## Layout

- `Sources/MCSourceCore`: downloading, mapping, decompiling, compiling and search for the Mac (Swift)
- `Sources/MCSource`: the Mac app (SwiftUI and AppKit)
- `Sources/mcsource-cli`: the same steps from a terminal
- `windows/MCSource.Core`: the same steps for Windows (C#)
- `windows/MCSource.App`: the Windows app (WPF)

## Credits

- [mcsrc](https://github.com/FabricMC/mcsrc) by FabricMC (MIT): the approach and the list of experimental versions
- [Vineflower](https://github.com/Vineflower/vineflower) (Apache 2.0): the decompiler
- [Tiny Remapper](https://github.com/FabricMC/tiny-remapper) by FabricMC (LGPL 3.0): applies Mojang's names
- [AvalonEdit](https://github.com/icsharpcode/AvalonEdit) (MIT): the code editor in the Windows app

Full notices are in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). MCSource itself is under the [MIT License](LICENSE).
