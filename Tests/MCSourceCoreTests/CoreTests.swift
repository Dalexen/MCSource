import Foundation
import Testing
@testable import MCSourceCore

@Test func convertsProGuardMappings() {
    let proguard = """
    # header
    com.example.Outer$Inner -> a$b:
        int[] counts -> c
        12:14:void <init>() -> <init>
        15:18:java.lang.String[][] join(int,com.example.Outer$Inner) -> d
        20:20:void com.other.Thing.inlined() -> e
        void run() -> f
    """
    #expect(MappingConverter.tiny(fromProGuard: proguard) == """
    tiny\t2\t0\tnamed\tofficial
    c\tcom/example/Outer$Inner\ta$b
    \tf\t[I\tcounts\tc
    \tm\t(ILcom/example/Outer$Inner;)[[Ljava/lang/String;\tjoin\td
    \tm\t()V\trun\tf

    """)
}

@Test func filtersVersionsLikeMcsrc() throws {
    func entry(_ id: String, _ date: String) -> String {
        #"{"id":"\#(id)","type":"release","url":"https://example.com/a.json","releaseTime":"\#(date)T10:00:00+00:00"}"#
    }
    let json = #"{"versions":["# + [
        entry("26.1", "2026-03-01"), entry("1.21.11", "2025-12-09"), entry("1.14.4", "2019-07-19"),
        entry("1.14.3", "2019-06-24"), entry("1.8.9", "2015-12-03"), entry("rd-132211", "2009-05-13"),
    ].joined(separator: ",") + "]}"
    let versions = try VersionCatalog.parse(Data(json.utf8))
    let ids = versions.map(\.id)
    #expect(ids.first == "26.1" && ids.contains("1.14.4") && ids.contains("rd-132211"))
    #expect(!ids.contains("1.14.3") && !ids.contains("1.8.9") && !ids.contains("1.14_combat-3"))
    #expect(ids.contains("1.21.11_unobfuscated"))
    #expect(versions.first { $0.id == "26.1" }?.isUnobfuscated == true)
    #expect(versions.first { $0.id == "1.21.11" }?.isUnobfuscated == false)
    #expect(VersionCatalog.experimental.count == 32)
    #expect(VersionCatalog.experimental.filter { !$0.isSnapshot }.isEmpty)
    #expect(versions.first { $0.id == "26.1" }?.isSnapshot == false)
}

@Test func readsJavaVersions() {
    #expect(JavaToolchain.parseMajor("JAVA_VERSION=\"21.0.4\"\n") == 21)
    #expect(JavaToolchain.parseMajor("X=1\nJAVA_VERSION=\"1.8.0_402\"\n") == 8)
    let have = [27, 21, 11].map { JavaToolchain(home: URL(filePath: "/jdk\($0)"), major: $0) }
    #expect(try! JavaToolchain.best(for: 8, from: have).major == 21)
    #expect(try! JavaToolchain.best(for: 25, from: have).major == 27)
    #expect(throws: SourceError.self) { try JavaToolchain.best(for: 25, from: [have[1]]) }
}

@Test func parsesCompilerErrors() {
    let found = SourceCompiler.parse([
        "/a b/src/net/X.java:12: error: ';' expected", "    int a: error: b", "/a b/src/net/Y.java:3: warning: old",
    ], base: "/a b/src/")
    #expect(found == [Diagnostic(id: 0, path: "net/X.java", line: 12, message: "';' expected")])
}

/// Compiles a tiny stand-in "game" through the real JDK: edits, broken edits, fallback and deletion.
@Suite struct CompilerTests {
    let storage = Storage(root: .temporaryDirectory.appending(path: "MCSource tests \(UUID().uuidString)"))
    var workspace: Workspace { storage.workspace("test", .client) }

    init() async throws {
        let files = FileManager.default
        let sources = [
            "pkg/A.java": "package pkg; public class A { public static String text() { return new Object() { public String toString() { return \"old\"; } }.toString(); } }",
            "pkg/B.java": "package pkg; public class B { public static void main(String[] a) { System.out.println(A.text()); } }",
            "pkg/C.java": "package pkg; public class C {}",
        ]
        for folder in [workspace.sources, workspace.pristine] {
            try files.createDirectory(at: folder.appending(path: "pkg"), withIntermediateDirectories: true)
        }
        for (path, text) in sources {
            try text.write(to: workspace.pristine.appending(path: path), atomically: true, encoding: .utf8)
            try files.copyItem(at: workspace.pristine.appending(path: path), to: workspace.sources.appending(path: path))
        }
        let jdk = try JavaToolchain.best(for: 17)
        let classes = storage.root.appending(path: "c")
        #expect(try await ProcessRunner.run(jdk.javac, ["--release", "17", "-d", classes.path]
            + sources.keys.map { workspace.pristine.appending(path: $0).path }) == 0)
        // A signed-looking jar: the build has to drop the signature.
        try files.createDirectory(at: classes.appending(path: "META-INF"), withIntermediateDirectories: true)
        try "x".write(to: classes.appending(path: "META-INF/MOJANG.SF"), atomically: true, encoding: .utf8)
        #expect(try await ProcessRunner.run(jdk.jar, ["--create", "--file", workspace.namedJar.path, "-C", classes.path, "."]) == 0)
        try JSONEncoder().encode(Workspace.Info(javaMajor: 17, classpath: [])).write(to: workspace.infoFile)
    }

    private func write(_ path: String, _ text: String) throws {
        try text.write(to: workspace.sources.appending(path: path), atomically: true, encoding: .utf8)
    }

    private func run(_ jar: URL) async throws -> [String] {
        let output = LineCollector()
        try await ProcessRunner.run(JavaToolchain.best(for: 17).java, ["-cp", jar.path, "pkg.B"], onLine: output.add)
        return output.all
    }

    @Test func compilesOnlyEdits() async throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        #expect(workspace.changes().isEmpty)
        await #expect(throws: SourceError.self) { try await SourceCompiler(workspace: workspace).build(.changes) { _ in } }
        try write("pkg/A.java", "package pkg; public class A { public static String text() { return \"new\"; } }")
        try FileManager.default.removeItem(at: workspace.sources.appending(path: "pkg/C.java"))
        let report = try await SourceCompiler(workspace: workspace).build(.changes) { _ in }
        let jar = try #require(report.jar)
        #expect(report.compiledFiles == 1)
        #expect(try await run(jar) == ["new"])
        let entries = try await Archive.entries(of: jar)
        #expect(!entries.contains("pkg/A$1.class") && !entries.contains("pkg/C.class") && !entries.contains("META-INF/MOJANG.SF"))
        #expect(entries.contains("pkg/B.class"))
        try workspace.revert("pkg/A.java")
        try workspace.revert("pkg/C.java")
        #expect(workspace.changes().isEmpty)
    }

    @Test func exportsEditsWithoutReplacingAnything() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        try write("pkg/A.java", "edited")
        let first = try workspace.export(to: storage.root, name: "copy")
        let second = try workspace.export(to: storage.root, name: "copy")
        #expect(first.lastPathComponent == "copy" && second.lastPathComponent == "copy 2")
        #expect(try String(contentsOf: second.appending(path: "pkg/A.java"), encoding: .utf8) == "edited")
        #expect(FileManager.default.fileExists(atPath: first.appending(path: "pkg/B.java").path))
    }

    @Test func brokenEditFailsInBothModes() async throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        try write("pkg/A.java", "package pkg;\npublic class A { int x = \"no\"; }")
        for mode in [BuildMode.changes, .everything] {
            let report = try await SourceCompiler(workspace: workspace).build(mode) { _ in }
            #expect(report.jar == nil)
            #expect(report.diagnostics.contains { $0.path == "pkg/A.java" && $0.line == 2 })
        }
    }

    @Test func editThatBreaksAnotherFileFails() async throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        // B calls A.text(), so removing it must be reported in B instead of shipping B's old class.
        try write("pkg/A.java", "package pkg; public class A { }")
        let report = try await SourceCompiler(workspace: workspace).build(.everything) { _ in }
        #expect(report.jar == nil && Set(report.diagnostics.map(\.path)) == ["pkg/B.java"])
    }

    @Test func badDecompilerOutputFallsBackToOriginalClass() async throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        // The same broken text in both folders means the decompiler, not the user, wrote it.
        try write("pkg/A.java", "package pkg; class A { oops }")
        try FileManager.default.removeItem(at: workspace.pristine.appending(path: "pkg/A.java"))
        try FileManager.default.copyItem(at: workspace.sources.appending(path: "pkg/A.java"), to: workspace.pristine.appending(path: "pkg/A.java"))
        let report = try await SourceCompiler(workspace: workspace).build(.everything) { _ in }
        #expect(report.originalFiles == ["pkg/A.java"] && report.compiledFiles == 2)
        #expect(try await run(#require(report.jar)) == ["old"])
    }
}

@Test func highlightsJava() {
    let text = "@A int é = foo(\"a\\\"//\", 'x', 1.5f); // Hi\n/* x */ Type t = MAX_SIZE;"
    let found = JavaHighlighter.spans(in: text).map { ((text as NSString).substring(with: $0.range), $0.token) }
    #expect(found.map(\.0) == ["@A", "int", "foo", "\"a\\\"//\"", "'x'", "1.5f", "// Hi", "/* x */", "Type"])
    #expect(found.map(\.1) == [.annotation, .keyword, .method, .string, .string, .number, .comment, .comment, .type])
    for broken in ["\"abc", "/* abc", "\"\"\" x", "'\\", ""] { _ = JavaHighlighter.spans(in: broken) }
}

@Test func findsDeclaringFile() {
    let paths: Set = ["a/One.java", "a/Two.java", "b/Two.java", "b/Outer.java", "c/Only.java"]
    let text = "package a;\nimport b.Two;\nimport b.Outer.Inner;\n"
    func find(_ type: String) -> String? { JavaNavigation.file(for: type, from: "a/One.java", text: text, among: paths) }
    #expect(find("Two") == "b/Two.java")
    #expect(find("Inner") == "b/Outer.java")
    #expect(find("One") == "a/One.java")
    #expect(find("Only") == "c/Only.java")
    #expect(find("Missing") == nil)
}

@Test func searchesText() async throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try "one\n  Two two\n\nlast TWO".write(to: folder.appending(path: "A.java"), atomically: true, encoding: .utf8)
    let hits = await SourceSearch.find("two", in: folder, paths: ["A.java"])
    #expect(hits == [SearchHit(path: "A.java", line: 2, preview: "Two two"), SearchHit(path: "A.java", line: 4, preview: "last TWO")])
}
