const std = @import("std");
const this = @import("build.zig.zon");

const Language = enum {
    @"en-us",
    @"zh-cn",
};

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const lang = b.option(
        Language,
        "lang",
        "",
    ) orelse .@"en-us";
    const lang_options = b.addOptions();
    lang_options.addOption(Language, "lang", lang);

    const module = b.createModule(.{
        .root_source_file = b.path("module/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    module.addOptions("language", lang_options);

    const ephanis = b.addModule(@tagName(this.name), .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "this", .module = b.createModule(.{
                .root_source_file = b.path("build.zig.zon"),
            }) },
        },
    });

    const test_ephanis = b.addTest(.{
        .root_module = ephanis,
        .test_runner = .{
            .path = b.path("tools/test-runner.zig"),
            .mode = .simple,
        },
    });
    test_ephanis.root_module.addImport(@tagName(this.name), ephanis);
    test_ephanis.root_module.addImport("module", module);
    const run_test_ephanis = b.addRunArtifact(test_ephanis);
    run_test_ephanis.addPassthruArgs();
    const test_ephanis_step = b.step(
        "test",
        "Test the module '" ++ @tagName(this.name) ++ "'",
    );
    test_ephanis_step.dependOn(&run_test_ephanis.step);
}
