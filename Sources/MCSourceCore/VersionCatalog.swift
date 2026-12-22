import Foundation

public enum VersionCatalog {
    static let manifestURL = URL(string: "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json")!

    private struct Manifest: Decodable { let versions: [GameVersion] }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// All versions whose source can be recovered, newest first. Falls back to the last saved list when offline.
    public static func load(cache: URL) async throws -> [GameVersion] {
        let data: Data
        do {
            data = try await Downloader.data(from: manifestURL)
            try? data.write(to: cache, options: .atomic)
        } catch {
            guard let saved = try? Data(contentsOf: cache) else { throw error }
            data = saved
        }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> [GameVersion] {
        let official = try decoder().decode(Manifest.self, from: data).versions
        return (official + experimental)
            .filter(\.isSupported)
            .sorted { $0.releaseTime > $1.releaseTime }
    }

    /// Versions Mojang published outside the launcher manifest, mirrored by FabricMC.
    /// List taken from mcsrc's experimental_versions.json (MIT licensed).
    static let experimental: [GameVersion] = experimentalTable.split(separator: "\n").compactMap { line in
        let fields = line.split(separator: " ").map(String.init)
        guard fields.count == 5, let url = URL(string: "https://maven.fabricmc.net/net/minecraft/" + fields[2]),
              let date = try? Date(fields[3], strategy: .iso8601) else { return nil }
        return GameVersion(id: fields[0], type: fields[1], url: url, releaseTime: date, sha1: fields[4])
    }

    private static let experimentalTable = """
        1.19_deep_dark_experimental_snapshot-1 pending 1_19_deep_dark_experimental_snapshot-1.json 2022-02-17T13:55:59Z c5b59acb75db612cf446b4ed4bd59b01e10092d1
        1.18_experimental-snapshot-7 pending 1_18_experimental-snapshot-7.json 2021-09-08T12:33:23Z 14611a3cefbf20d4f3650d77b96cb5fc34583b54
        1.18_experimental-snapshot-6 pending 1_18_experimental-snapshot-6.json 2021-09-01T12:53:14Z 6db9abc0add141e855ae8d5ff02cb3e6c77d4bf1
        1.18_experimental-snapshot-5 pending 1_18_experimental-snapshot-5.json 2021-08-25T14:41:57Z 6c72791d6d60416b59735ff49939532786ecd622
        1.18_experimental-snapshot-4 pending 1_18_experimental-snapshot-4.json 2021-08-17T16:10:25Z 47f19021e869e24f273d38610e46c6fa04639a44
        1.18_experimental-snapshot-3 pending 1_18_experimental-snapshot-3.json 2021-08-10T12:42:45Z d03637684dfe3653e8d617e86f81fffb86d5d4c5
        1.18_experimental-snapshot-2 pending 1_18_experimental-snapshot-2.json 2021-07-20T13:35:08Z a535296b2b992603fa9c51b07e4e7647cf80145e
        1.18_experimental-snapshot-1 pending 1_18_experimental-snapshot-1.json 2021-07-13T12:54:19Z 8c6436f0a28aeabfa9c761fb95578ba584b4872c
        1.16_combat-6 pending 1_16_combat-6.json 2020-08-26T06:24:28Z 13538e25d9c817f2f4ab112eaeae293ed3d53d6c
        1.16_combat-5 pending 1_16_combat-5.json 2020-08-21T09:23:13Z a93a5b8801c917906325384047227961a98e9389
        1.16_combat-3 pending 1_16_combat-3.json 2020-08-14T09:02:15Z 334f2344329e8e8a0f63a89e2090677a7dae170b
        1.16_combat-2 pending 1_16_combat-2.json 2020-08-13T11:56:30Z 5814d378438bdb1762d59c827c1a07d7d3b0d99e
        1.16_combat-1 pending 1_16_combat-1.json 2020-08-12T14:07:25Z ff9274b717482d7ac0ff69e21befb246bf1475fe
        1.16_combat-0 pending 1_16_combat-0.json 2020-08-07T10:44:47Z 0b9a1b9fb5c3f4a1f9e87c294992328dab82c919
        1.15_combat-6 pending 1_15_combat-6.json 2020-01-15T09:46:35Z 2c1f065fef82d9ab89db539e32a294e54c64ff1a
        1.15_combat-1 pending 1_15_combat-1.json 2019-11-29T15:41:39Z 1ef4d534cb701e724c90c09ed13860a9fc2a66ae
        1.14_combat-3 pending 1_14_combat-3.json 2019-10-31T14:31:38Z 787894b3d4b2891e79525bea730fdd39c666a4f8
        1.14_combat-0 pending 1_14_combat-0.json 2019-08-13T07:33:42Z a00fd763c4dc6a162cd543f261df1b2d50643d54
        1.14_combat-212796 pending 1_14_combat-212796.json 2019-06-20T13:23:44Z 92cdadc68dab490d2d8b287b5374a01be05a8b06
        23w13a_or_b_original removed 23w13a_or_b_original.json 2023-04-01T07:24:50Z 469f0d1416f2b25a8829d7991c11be3411813bf1
        24w14potato_original removed 24w14potato_original.json 2024-04-01T08:41:32Z 4e54c25e6eafdf0a2f1f6e86fb1b8c1d239dd8d5
        25w45a_unobfuscated unobfuscated 25w45a_unobfuscated.json 2025-11-04T14:07:08Z 7a3c149f148b6aa5ac3af48c4f701adea7e5b615
        25w46a_unobfuscated unobfuscated 25w46a_unobfuscated.json 2025-11-11T13:20:54Z 314ade2afeada364047798e163ef8e82427c69e1
        1.21.11-pre1_unobfuscated unobfuscated 1_21_11-pre1_unobfuscated.json 2025-11-19T08:30:46Z 9c267f8dda2728bae55201a753cdd07b584709f1
        1.21.11-pre2_unobfuscated unobfuscated 1_21_11-pre2_unobfuscated.json 2025-11-21T12:07:21Z 2955ce0af0512fdfe53ff0740b017344acf6f397
        1.21.11-pre3_unobfuscated unobfuscated 1_21_11-pre3_unobfuscated.json 2025-11-25T14:14:30Z 579bf3428f72b5ea04883d202e4831bfdcb2aa8d
        1.21.11-pre4_unobfuscated unobfuscated 1_21_11-pre4_unobfuscated.json 2025-12-01T13:40:12Z 410ce37a2506adcfd54ef7d89168cfbe89cac4cb
        1.21.11-pre5_unobfuscated unobfuscated 1_21_11-pre5_unobfuscated.json 2025-12-03T13:34:06Z 1028441ca6d288bbf2103e773196bf524f7260fd
        1.21.11-rc1_unobfuscated unobfuscated 1_21_11-rc1_unobfuscated.json 2025-12-04T15:56:55Z 5d3ee0ef1f0251cf7e073354ca9e085a884a643d
        1.21.11-rc2_unobfuscated unobfuscated 1_21_11-rc2_unobfuscated.json 2025-12-05T11:57:45Z 9282a3fb154d2a425086c62c11827281308bf93b
        1.21.11-rc3_unobfuscated unobfuscated 1_21_11-rc3_unobfuscated.json 2025-12-08T13:59:34Z ce3f7ac6d0e9d23ea4e5f0354b91ff15039d9931
        1.21.11_unobfuscated unobfuscated 1_21_11_unobfuscated.json 2025-12-09T12:43:15Z 327be7759157b04495c591dbb721875e341877af
        """
}
