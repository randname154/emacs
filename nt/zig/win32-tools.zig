// SPDX-License-Identifier: GPL-3.0-or-later
//! Upstream's nt/Makefile.in desktop programs and the launcher smoke test.
const std = @import("std");
const Version = @import("version.zig");
const Build = std.Build;

const Tool = enum {
    runemacs,
    addpm,
    cmdproxy,
    ddeclient,

    fn internal(tool: Tool) bool {
        return tool == .cmdproxy or tool == .ddeclient;
    }
};

pub fn addDesktop(
    b: *Build,
    target: Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    version: Version,
    paths: *Build.Step.ConfigHeader,
    resource: Build.LazyPath,
    gnulib: *Build.Step.Compile,
    native: bool,
) void {
    const helpers = b.step("win32-tools", "Build and install Emacs's Win32 helpers (not the editor)");
    const smoke = b.step("test-win32", "Run the Win32 launcher smoke test on a native Windows host");
    const install = b.getInstallStep();
    const helper_headers = b.addWriteFiles();
    const helper_config = helper_headers.addCopyFile(b.path("nt/zig/helper-config.h"), "config.h");
    const libexec = version.libexec(b);

    for (std.enums.values(Tool)) |tool| {
        const name = @tagName(tool);
        const m = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
        m.addIncludePath(helper_config.dirname());
        m.addCSourceFile(.{ .file = b.path(b.fmt("nt/{s}.c", .{name})), .flags = &.{"-std=gnu17"} });
        switch (tool) {
            .runemacs => m.addWin32ResourceFile(.{
                .file = resource,
                .flags = &.{"/DWIN64"},
                .include_paths = &.{b.path("nt")},
            }),
            .addpm => {
                m.addConfigHeader(paths);
                m.addCMacro("MINGW_W64", "1");
                m.linkLibrary(gnulib);
                for ([_][]const u8{ "ole32", "uuid" }) |lib|
                    m.linkSystemLibrary(lib, .{ .use_pkg_config = .no });
            },
            else => {},
        }

        const exe = b.addExecutable(.{ .name = name, .root_module = m });
        exe.subsystem = if (tool == .runemacs) .windows else .console;
        const installed_helper = b.addInstallArtifact(exe, .{});
        helpers.dependOn(&installed_helper.step);
        if (tool.internal()) {
            // Keep the diagnostic bin/ copies accessible through win32-tools.
            install.dependOn(&b.addInstallFile(exe.getEmittedBin(), b.fmt("{s}/{s}.exe", .{ libexec, name })).step);
        } else install.dependOn(&installed_helper.step);
        if (tool == .runemacs) {
            if (native) smoke.dependOn(&launcherProbe(b, target, optimize, exe).step) else smoke.dependOn(&b.addFail("Native launcher smoke test requires an x86_64 Windows build host.").step);
        }
    }
}

fn launcherProbe(b: *Build, target: Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, launcher: *Build.Step.Compile) *Build.Step.Run {
    const stub = b.addExecutable(.{
        .name = "emacs",
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
    });
    stub.root_module.addCSourceFile(.{ .file = b.path("nt/zig/launch-probe.c") });

    const files = b.addWriteFiles();
    const probe = files.addCopyFile(launcher.getEmittedBin(), "path with spaces/runemacs.exe");
    _ = files.addCopyFile(stub.getEmittedBin(), "path with spaces/emacs.exe");
    const run = b.addRunFile(probe);
    run.addArgs(&.{ "-wait", "hello windows" });
    run.expectExitCode(42);
    return run;
}
