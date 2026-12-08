// SPDX-License-Identifier: GPL-3.0-or-later
const std = @import("std");

pub fn add(b: *std.Build, editor: *std.Build.Module) void {
    const local = b.option([]const u8, "tracy-archive", "Absolute path to the SHA-256-pinned Tracy source archive (optional offline mirror)");
    const source = @import("win32-deps.zig").pinnedSource(
        b,
        "tracy-0.14.1",
        "https://codeload.github.com/wolfpld/tracy/tar.gz/refs/tags/v0.14.1",
        "bf4af567e9c7524d07f3caa745fad02fb33bd5694f11910750382d1efbb251c1",
        local,
    );
    const public = source.path(b, "public");
    b.getInstallStep().dependOn(&b.addInstallFile(source.path(b, "LICENSE"), "share/licenses/tracy/LICENSE").step);
    const client = b.createModule(.{
        .target = editor.resolved_target.?,
        .optimize = .ReleaseFast,
        .link_libcpp = true,
    });
    const flags = [_][]const u8{
        "TRACY_ENABLE",            "TRACY_ON_DEMAND",
        "TRACY_ONLY_LOCALHOST",    "TRACY_NO_BROADCAST",
        "TRACY_NO_CALLSTACK",      "TRACY_NO_SAMPLING",
        "TRACY_NO_SYSTEM_TRACING", "TRACY_NO_CRASH_HANDLER",
        "TRACY_MANUAL_LIFETIME",   "TRACY_DELAYED_INIT",
    };
    for (flags) |flag| {
        client.addCMacro(flag, "1");
        editor.addCMacro(flag, "1");
    }
    client.addCMacro("WINVER", "0x0A00");
    client.addCMacro("_WIN32_WINNT", "0x0A00");
    client.addCSourceFile(.{ .file = public.path(b, "TracyClient.cpp"), .flags = &.{"-std=c++20"} });
    client.addIncludePath(public);
    client.addCSourceFile(.{ .file = b.path("nt/zig/tracy-connection.cpp"), .flags = &.{"-std=c++20"} });
    for ([_][]const u8{ "ws2_32", "dbghelp", "secur32" }) |name|
        client.linkSystemLibrary(name, .{ .use_pkg_config = .no });
    editor.linkLibrary(b.addLibrary(.{ .name = "tracy-client", .root_module = client, .linkage = .static }));
    editor.addCMacro("EMACS_TRACY", "1");
    editor.addIncludePath(public);
    editor.addCSourceFile(.{ .file = b.path("src/emacs-tracy.c"), .flags = &.{"-std=gnu17"} });
}
