const std = @import("std");
const freenet = @import("freenet");

/// The name of Pixie's signing key, as `fdev website init pixie` made it.
const signing_key = "pixie";

pub fn build(b: *std.Build) void {
    const dep = b.dependencyFromBuildZig(freenet, .{});
    const is_release = b.option(bool, "release", "A release for the real network: fail unless every module matches release/hashes.txt") orelse false;
    // nodetests/ builds Pixie with its own test key, so the node tests never need
    // (or touch) the real one. Another key is another Pixie id, so a release refuses it.
    const test_key = b.option([]const u8, "signing-key", "Test only: sign with this key instead of `pixie` (a name for `fdev website init`, or a .key file: a 32-byte seed as hex)");
    if (is_release and test_key != null) std.process.fatal("-Dsigning-key is for testing: a release is signed with the `pixie` key", .{});
    const key = test_key orelse signing_key;

    // The view counter of a public image (see src/views.zig).
    const views = freenet.addContract(b, dep, .{
        .name = "pixie_views",
        .root_source_file = b.path("src/views.zig"),
    });
    // Your private list of uploads, on your own node.
    const uploads = freenet.addDelegate(b, dep, .{
        .name = "uploads",
        .root_source_file = b.path("src/uploads.zig"),
    });

    // tools/gen_page.zig builds the uploader page, with both image viewers (and
    // freenet.js for them) inlined, plus the two viewer pins: `sealed_viewer`
    // (the exact encrypted viewer page and its hash, which pixie_sealed accepts)
    // and `public_viewer` (the public viewer template, which pixie_image fills in
    // from an image's metadata and accepts). The public viewer gets pixie_views'
    // code hash and Pixie's own id (for its "Share your own images" link) here.
    // It checks the viewers against src/common.zig's page limit.
    const common = b.createModule(.{ .root_source_file = b.path("src/common.zig") });
    const gen = b.addExecutable(.{
        .name = "pixie-gen-page",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/gen_page.zig"),
            .target = b.graph.host,
            .optimize = .safe,
            .imports = &.{.{ .name = "common", .module = common }},
        }),
    });

    // The real build. Pixie's id comes from the signing key (it doesn't depend
    // on the page), so the viewer can link to the Pixie that built it.
    const pages = generate(b, dep, gen, views, freenet.addAppId(b, dep, key));
    const image = imageContract(b, dep, pages.public_viewer);
    const sealed = sealedContract(b, dep, pages.sealed_viewer);
    // Albums (PX-02): the contract, and the delegate that keeps their keys.
    const album = albumContract(b, dep, pages.album_viewer);
    const albums = freenet.addDelegate(b, dep, .{
        .name = "albums",
        .root_source_file = b.path("src/albums.zig"),
    });

    // Every module against release/hashes.txt (a changed module is a new key;
    // AGENTS.md, "Releases"), and for the page the uploads delegates of earlier
    // releases (it carries their entries over) and their pixie_image contracts
    // (it accepts their images to keep). Only a release build fails on a difference.
    const release_tool = b.addExecutable(.{ .name = "pixie-release", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/release.zig"),
        .target = b.graph.host,
    }) });
    const release = b.addRunArtifact(release_tool);
    release.addArg(if (is_release) "release" else "test");
    release.addFileArg(b.path("release/hashes.txt"));
    const previous = release.addOutputFileArg("previous.js");
    release.addArtifactArg2(uploads, .{ .prefix = "uploads=" });
    release.addArtifactArg2(albums, .{ .prefix = "albums=" });
    for ([_]*std.Build.Step.Compile{ image, sealed, views, album }) |c| release.addArtifactArg2(c, .{ .prefix = b.fmt("{s}=", .{c.name}) });

    // Its own contract is the library's web container: a site signed by the
    // key `fdev website init pixie` made. That gives Pixie an id that stays the
    // same across builds, which the uploads delegate checks (`requireApp`).
    const app = freenet.addWebApp(b, dep, .{
        .page = pages.page,
        .signing_key = key,
        .delegates = &.{ uploads, albums },
        .contracts = &.{ image, sealed, views, album },
        .files = &.{.{ .name = "previous.js", .path = previous }},
    });
    release.addArtifactArg2(app.contract, .{ .prefix = "site=" });
    b.getInstallStep().dependOn(&release.step);
    b.getInstallStep().dependOn(app.install);

    // Tests use the same pages with a made-up id (32 zero bytes), so
    // `zig build test` works without the signing key.
    const test_pages = generate(b, dep, gen, views, b.addWriteFiles().add("app_id.txt", "11111111111111111111111111111111"));
    const test_step = b.step("test", "Run unit tests and Wasm ABI checks");
    const album_viewer = test_pages.album_viewer;
    freenet.addTests(b, dep, test_step, .{
        .sources = &.{ b.path("src/views.zig"), b.path("src/uploads.zig"), b.path("src/albums.zig") },
        .delegates = &.{ uploads, albums },
        .contracts = &.{
            imageContract(b, dep, test_pages.public_viewer),
            sealedContract(b, dep, test_pages.sealed_viewer),
            albumContract(b, dep, album_viewer),
            views,
            app.contract,
        },
    });
    // image.zig and sealed.zig also need their generated viewer pins, which
    // addTests can't add.
    const image_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/image.zig"),
        .target = b.graph.host,
        .imports = &.{
            .{ .name = "freenet", .module = dep.module("freenet") },
            .{ .name = "public_viewer", .module = test_pages.public_viewer },
        },
    }) });
    test_step.dependOn(&b.addRunArtifact(image_tests).step);
    const sealed_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/sealed.zig"),
        .target = b.graph.host,
        .imports = &.{
            .{ .name = "freenet", .module = dep.module("freenet") },
            .{ .name = "sealed_viewer", .module = test_pages.sealed_viewer },
        },
    }) });
    test_step.dependOn(&b.addRunArtifact(sealed_tests).step);
    const album_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/album.zig"),
        .target = b.graph.host,
        .imports = &.{
            .{ .name = "freenet", .module = dep.module("freenet") },
            .{ .name = "album_viewer", .module = album_viewer },
        },
    }) });
    test_step.dependOn(&b.addRunArtifact(album_tests).step);
    const gen_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tools/gen_page.zig"),
        .target = b.graph.host,
        .imports = &.{.{ .name = "common", .module = common }},
    }) });
    test_step.dependOn(&b.addRunArtifact(gen_tests).step);
    const release_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tools/release.zig"),
        .target = b.graph.host,
    }) });
    test_step.dependOn(&b.addRunArtifact(release_tests).step);
}

const Pages = struct {
    /// The uploader page.
    page: std.Build.LazyPath,
    sealed_viewer: *std.Build.Module,
    public_viewer: *std.Build.Module,
    /// The album page and its hash (pixie_album accepts only that page).
    album_viewer: *std.Build.Module,
};

/// Runs tools/gen_page.zig with Pixie's id from `app_id` (a text file, base58).
fn generate(b: *std.Build, dep: *std.Build.Dependency, gen: *std.Build.Step.Compile, views: *std.Build.Step.Compile, app_id: std.Build.LazyPath) Pages {
    const run = b.addRunArtifact(gen);
    run.addFileArg2(b.path("web/index.html"), .{});
    run.addFileArg2(b.path("web/viewer.html"), .{});
    run.addFileArg2(b.path("web/sealed.html"), .{});
    run.addFileArg2(b.path("web/album.html"), .{});
    run.addFileArg2(dep.path("js/freenet.js"), .{});
    run.addFileArg2(b.path("build.zig.zon"), .{}); // .version, shown next to the logo
    run.addArtifactArg2(views, .{});
    run.addFileArg2(app_id, .{});
    return .{
        .page = run.addOutputFileArg2("index.html", .{}),
        .sealed_viewer = b.createModule(.{ .root_source_file = run.addOutputFileArg2("sealed_viewer.zig", .{}) }),
        .public_viewer = b.createModule(.{ .root_source_file = run.addOutputFileArg2("public_viewer.zig", .{}) }),
        .album_viewer = b.createModule(.{ .root_source_file = run.addOutputFileArg2("album_viewer.zig", .{}) }),
    };
}

/// One instance per public image (see src/image.zig).
fn imageContract(b: *std.Build, dep: *std.Build.Dependency, public_viewer: *std.Build.Module) *std.Build.Step.Compile {
    const c = freenet.addContract(b, dep, .{ .name = "pixie_image", .root_source_file = b.path("src/image.zig") });
    c.root_module.addImport("public_viewer", public_viewer);
    return c;
}

/// One instance per encrypted image (see src/sealed.zig).
fn sealedContract(b: *std.Build, dep: *std.Build.Dependency, sealed_viewer: *std.Build.Module) *std.Build.Step.Compile {
    const c = freenet.addContract(b, dep, .{ .name = "pixie_sealed", .root_source_file = b.path("src/sealed.zig") });
    c.root_module.addImport("sealed_viewer", sealed_viewer);
    return c;
}

/// One instance per album (see src/album.zig).
fn albumContract(b: *std.Build, dep: *std.Build.Dependency, album_viewer: *std.Build.Module) *std.Build.Step.Compile {
    const c = freenet.addContract(b, dep, .{ .name = "pixie_album", .root_source_file = b.path("src/album.zig") });
    c.root_module.addImport("album_viewer", album_viewer);
    return c;
}
