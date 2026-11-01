const std = @import("std");
const freenet = @import("freenet");

pub fn build(b: *std.Build) void {
    const dep = b.dependencyFromBuildZig(freenet, .{});

    // One instance per public image (see src/image.zig).
    const image = freenet.addContract(b, dep, .{
        .name = "pixie_image",
        .root_source_file = b.path("src/image.zig"),
    });
    // One instance per encrypted image (see src/sealed.zig).
    const sealed = freenet.addContract(b, dep, .{
        .name = "pixie_sealed",
        .root_source_file = b.path("src/sealed.zig"),
    });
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
    // freenet.js for them) inlined, and `sealed_viewer`: the exact encrypted
    // viewer page and its hash, which pixie_sealed pins.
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
    const gen_page = b.addRunArtifact(gen);
    gen_page.addFileArg2(b.path("web/index.html"), .{});
    gen_page.addFileArg2(b.path("web/viewer.html"), .{});
    gen_page.addFileArg2(b.path("web/sealed.html"), .{});
    gen_page.addFileArg2(dep.path("js/freenet.js"), .{});
    gen_page.addFileArg2(b.path("build.zig.zon"), .{}); // .version, shown next to the logo
    const page = gen_page.addOutputFileArg2("index.html", .{});
    const sealed_viewer = b.createModule(.{ .root_source_file = gen_page.addOutputFileArg2("sealed_viewer.zig", .{}) });
    sealed.root_module.addImport("sealed_viewer", sealed_viewer);

    // Its own contract is the library's web container: a site signed by the
    // key `fdev website init pixie` made. That gives Pixie an id that stays the
    // same across builds, which the uploads delegate checks (`requireApp`).
    const app = freenet.addWebApp(b, dep, .{
        .page = page,
        .signing_key = "pixie",
        .delegates = &.{uploads},
        .contracts = &.{ image, sealed, views },
    });
    b.getInstallStep().dependOn(app.install);

    const test_step = b.step("test", "Run unit tests and Wasm ABI checks");
    freenet.addTests(b, dep, test_step, .{
        .sources = &.{ b.path("src/image.zig"), b.path("src/views.zig"), b.path("src/uploads.zig") },
        .delegates = &.{uploads},
        .contracts = &.{ image, sealed, views, app.contract },
    });
    // sealed.zig also needs the generated `sealed_viewer`, which addTests can't add.
    const sealed_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/sealed.zig"),
        .target = b.graph.host,
        .imports = &.{
            .{ .name = "freenet", .module = dep.module("freenet") },
            .{ .name = "sealed_viewer", .module = sealed_viewer },
        },
    }) });
    test_step.dependOn(&b.addRunArtifact(sealed_tests).step);
    const gen_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tools/gen_page.zig"),
        .target = b.graph.host,
        .imports = &.{.{ .name = "common", .module = common }},
    }) });
    test_step.dependOn(&b.addRunArtifact(gen_tests).step);
}
