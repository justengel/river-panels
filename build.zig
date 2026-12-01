const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const desk = b.createModule(.{
        .root_source_file = b.path("examples/script.zig"),
        .target = target,
        .optimize = optimize,
    });

    // The face lives under share/fonts so its license sits beside it. The
    // module root is that directory, which is what @embedFile is allowed to read.
    const builtin_face = b.createModule(.{
        .root_source_file = b.path("share/fonts/face.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "river-panels",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "builtin_face", .module = builtin_face },
            },
        }),
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Print the layout a command script builds");
    run_step.dependOn(&run_cmd.step);

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "desk", .module = desk },
                .{ .name = "builtin_face", .module = builtin_face },
            },
        }),
    });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run layout and command tests");
    test_step.dependOn(&run_tests.step);

    const wasm_target = b.resolveTargetQuery(.{
        .cpu_arch = .wasm32,
        .os_tag = .freestanding,
    });
    const wasm = b.addExecutable(.{
        .name = "panel-demo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/demo.zig"),
            .target = wasm_target,
            .optimize = .ReleaseSmall,
            .single_threaded = true,
        }),
    });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    wasm.export_memory = true;

    const pack = b.addExecutable(.{
        .name = "pack-demo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/pack_demo.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const run_pack = b.addRunArtifact(pack);
    run_pack.addFileArg(wasm.getEmittedBin());
    run_pack.addFileArg(b.path("demo/panel.html"));
    const html = run_pack.addOutputFileArg("river-panels.html");
    const install_html = b.addInstallFile(html, "river-panels.html");
    const demo_step = b.step("demo", "Write zig-out/river-panels.html");
    demo_step.dependOn(&install_html.step);
}
