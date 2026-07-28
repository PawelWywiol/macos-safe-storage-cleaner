import Foundation
import Testing

@testable import SafeStorageCore

/// The project sweep is the only feature where the user, not the catalog, chooses what gets
/// walked. These tests are about the boundary of that choice: what a nominated folder may be,
/// and what may be removed from inside it.
@Suite("Project root")
struct ProjectRootTests {

    private let denylist = Denylist(entries: [
        .init(path: "~/Documents", reason: "dokumenty")
    ])

    @Test("The home directory itself is too broad to nominate")
    func homeIsRefused() {
        #expect(
            ProjectRoot.rejection(for: NSHomeDirectory(), denylist: denylist) == .homeItself)
    }

    @Test("A folder outside the home directory is refused")
    func outsideHomeIsRefused() {
        #expect(ProjectRoot.rejection(for: "/usr/local", denylist: denylist) == .outsideHome)
        #expect(ProjectRoot.rejection(for: "/", denylist: denylist) == .outsideHome)
    }

    /// `~/Library` holds application state, not projects. Nothing good comes of walking it,
    /// and the denylist alone does not cover all of it.
    @Test("~/Library is refused even where the denylist says nothing")
    func libraryIsRefused() {
        #expect(
            ProjectRoot.rejection(for: NSHomeDirectory() + "/Library/Caches", denylist: denylist)
                == .insideLibrary)
    }

    @Test("A denylisted folder is refused with the denylist's own reason")
    func denylistedIsRefused() {
        #expect(
            ProjectRoot.rejection(for: NSHomeDirectory() + "/Documents/code", denylist: denylist)
                == .denied(reason: "dokumenty"))
    }

    @Test("A folder that is not there is refused rather than swept as empty")
    func missingIsRefused() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        #expect(
            ProjectRoot.rejection(
                for: tree.root.appendingPathComponent("nope").path,
                denylist: denylist, home: tree.root.path) == .notFound)
    }

    /// A symlink is refused outright rather than resolved: the folder the user picked and the
    /// folder that would be walked would be two different things, and only one is on screen.
    @Test("A symlinked folder is refused")
    func symlinkIsRefused() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let real = try tree.directory("real/code")
        let link = try tree.symlink("real/link", to: real)
        #expect(
            ProjectRoot.rejection(for: link.path, denylist: denylist, home: tree.root.path)
                == .symbolicLink)
    }

    @Test("An ordinary project folder is accepted")
    func ordinaryFolderIsAccepted() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let code = try tree.directory("code")
        #expect(
            ProjectRoot.rejection(for: code.path, denylist: denylist, home: tree.root.path) == nil)
    }
}

@Suite("Sweep catalog")
struct SweepCatalogTests {

    @Test("The bundled catalog loads and has no structural defects")
    func bundledIsClean() throws {
        let catalog = try SweepCatalog.bundled()
        #expect(!catalog.targets.isEmpty)
        #expect(catalog.defects().isEmpty)
    }

    /// Same rule as the main catalog: an artifact nobody documented is an artifact nobody
    /// verified, and it does not belong in a list of things the app will delete.
    @Test("Every target cites a source and names a marker file")
    func everyTargetIsJustified() throws {
        for target in try SweepCatalog.bundled().targets {
            #expect(target.source.hasPrefix("https://"), "\(target.id)")
            #expect(!target.markers.isEmpty, "\(target.id)")
            #expect(!target.reclaims.isEmpty, "\(target.id)")
        }
    }

    @Test("A relative path that climbs out of the project is a defect")
    func escapingPathIsADefect() {
        let catalog = SweepCatalog(targets: [
            SweepTarget(
                id: "bad", label: "x", ecosystem: "x", relativePath: "../../etc",
                markers: ["package.json"], tier: .safe, reclaims: "x",
                source: "https://example.com")
        ])
        #expect(catalog.defects().contains(.relativePathEscapes("bad")))
    }

    @Test("A target with no marker file is a defect")
    func markerlessIsADefect() {
        let catalog = SweepCatalog(targets: [
            SweepTarget(
                id: "bad", label: "x", ecosystem: "x", relativePath: "dist", markers: [],
                tier: .safe, reclaims: "x", source: "https://example.com")
        ])
        #expect(catalog.defects().contains(.noMarkers("bad")))
    }
}

@Suite("Project sweeper")
struct ProjectSweeperTests {

    private let catalog = SweepCatalog(targets: [
        SweepTarget(
            id: "node", label: "node_modules", ecosystem: "Node", relativePath: "node_modules",
            markers: ["package.json"], tier: .caveat, reclaims: "deps",
            source: "https://example.com"),
        SweepTarget(
            id: "next", label: ".next", ecosystem: "Next", relativePath: ".next",
            markers: ["package.json"], tier: .safe, reclaims: "build",
            source: "https://example.com"),
        SweepTarget(
            id: "cargo", label: "target", ecosystem: "Rust", relativePath: "target",
            markers: ["Cargo.toml"], tier: .caveat, reclaims: "build",
            source: "https://example.com"),
    ])

    private func sweeper(_ tree: TempTree) -> ProjectSweeper {
        ProjectSweeper(catalog: catalog, denylist: Denylist(entries: []), home: tree.root.path)
    }

    /// The headline safety property. A directory named `node_modules` with no `package.json`
    /// beside it is somebody's folder, not a dependency tree — `find -name node_modules` cannot
    /// tell the difference and this must.
    @Test("A directory is only swept when its project marker is present")
    func markerIsRequired() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }

        try tree.file("code/real-project/package.json", bytes: 10)
        try tree.file("code/real-project/node_modules/dep/index.js", bytes: 4096)
        try tree.file("code/holiday-photos/node_modules/DSC_0001.jpg", bytes: 4096)

        let result = sweeper(tree).sweep(
            root: tree.root.appendingPathComponent("code").path, targetIDs: ["node"])

        #expect(result.candidates.count == 1)
        #expect(result.candidates.first?.path.hasSuffix("real-project/node_modules") == true)
    }

    /// The marker also has to be the *right* marker: a Node project has no business having its
    /// `target` directory removed because a Rust rule was ticked.
    @Test("A marker from another ecosystem does not unlock a target")
    func markerMustMatchTheEcosystem() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }

        try tree.file("code/web/package.json", bytes: 10)
        try tree.file("code/web/target/audience.md", bytes: 4096)

        let result = sweeper(tree).sweep(
            root: tree.root.appendingPathComponent("code").path, targetIDs: ["cargo"])
        #expect(result.candidates.isEmpty)
    }

    @Test("Every workspace of a monorepo is found")
    func monorepoWorkspacesAreFound() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }

        try tree.file("code/mono/package.json", bytes: 10)
        try tree.file("code/mono/node_modules/dep/index.js", bytes: 4096)
        try tree.file("code/mono/packages/ui/package.json", bytes: 10)
        try tree.file("code/mono/packages/ui/.next/build.js", bytes: 4096)

        let result = sweeper(tree).sweep(
            root: tree.root.appendingPathComponent("code").path, targetIDs: ["node", "next"])
        #expect(result.candidates.count == 2)
        #expect(result.projectCount == 2)
    }

    /// A dependency tree contains thousands of `package.json` files. Treating each as a project
    /// would turn one sweep into a walk of every package on the disk.
    @Test("Packages inside node_modules are not treated as projects")
    func dependenciesAreNotProjects() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }

        try tree.file("code/app/package.json", bytes: 10)
        try tree.file("code/app/node_modules/left-pad/package.json", bytes: 10)
        try tree.file("code/app/node_modules/left-pad/node_modules/x/index.js", bytes: 4096)

        let result = sweeper(tree).sweep(
            root: tree.root.appendingPathComponent("code").path, targetIDs: ["node"])
        #expect(result.projectCount == 1)
        #expect(result.candidates.count == 1)
        #expect(result.candidates.first?.path.hasSuffix("app/node_modules") == true)
    }

    @Test("A symlinked artifact is left alone")
    func symlinkedArtifactIsSkipped() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }

        try tree.file("code/app/package.json", bytes: 10)
        let elsewhere = try tree.directory("elsewhere/shared-modules")
        try tree.file("elsewhere/shared-modules/dep.js", bytes: 4096)
        try tree.symlink("code/app/node_modules", to: elsewhere)

        let result = sweeper(tree).sweep(
            root: tree.root.appendingPathComponent("code").path, targetIDs: ["node"])
        #expect(result.candidates.isEmpty)
    }

    @Test("A folder that cannot be used reports why instead of returning nothing")
    func rejectionIsReported() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let result = sweeper(tree).sweep(root: "/usr/local", targetIDs: ["node"])
        #expect(result.rejection == .outsideHome)
        #expect(!result.isUsable)
    }

    /// Reporting a nested pair would double-count the bytes and then try to trash a directory
    /// that had already gone to the Trash inside its parent.
    @Test("A candidate inside another candidate is dropped")
    func nestedCandidatesAreDeduplicated() {
        let outer = SweepCandidate(
            targetID: "node", projectPath: "/h/p", path: "/h/p/node_modules",
            measurement: .init())
        let inner = SweepCandidate(
            targetID: "vite", projectPath: "/h/p", path: "/h/p/node_modules/.vite",
            measurement: .init())
        let sibling = SweepCandidate(
            targetID: "next", projectPath: "/h/p", path: "/h/p/.next", measurement: .init())

        let kept = ProjectSweeper.removeNested([inner, outer, sibling])
        #expect(kept.map(\.path).sorted() == ["/h/p/.next", "/h/p/node_modules"])
    }
}
