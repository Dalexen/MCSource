Download Minecraft versions, read and search their Java source, edit it and compile it again.

| Download | For |
| --- | --- |
| `MCSource-macOS.zip` | macOS 15 or newer, Apple silicon and Intel. Liquid Glass on macOS 26 and newer. |
| `MCSource-windows-x64.zip` | Windows 10 and 11 on Intel and AMD PCs |
| `MCSource-windows-arm64.zip` | Windows 11 on Arm PCs |

You also need a [Java Development Kit](https://adoptium.net): version 25 covers every Minecraft version so far.

The apps are not signed with a paid certificate, so the first start needs one extra step:

- **Mac:** open the app once, then choose **Open Anyway** in System Settings > Privacy & Security.
- **Windows:** choose **More info**, then **Run anyway**.

`SHA256SUMS.txt` lists the checksums. To avoid the warnings altogether, [build it yourself](https://github.com/Dalexen/MCSource#build-it-yourself).

Based on [FabricMC/mcsrc](https://github.com/FabricMC/mcsrc). Uses [Vineflower](https://github.com/Vineflower/vineflower), [Tiny Remapper](https://github.com/FabricMC/tiny-remapper) and [AvalonEdit](https://github.com/icsharpcode/AvalonEdit). Not affiliated with FabricMC, Mojang or Microsoft, and contains no Minecraft code.
