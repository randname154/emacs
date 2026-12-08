// SPDX-License-Identifier: GPL-3.0-or-later
const std = @import("std");

pub fn add(b: *std.Build, editor: *std.Build.Module, source: std.Build.LazyPath, sampling: bool) void {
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
        "TRACY_NO_CONTEXT_SWITCH", "TRACY_NO_VSYNC_CAPTURE",
        "TRACY_NO_CRASH_HANDLER",  "TRACY_MANUAL_LIFETIME",
        "TRACY_DELAYED_INIT",
    };
    for (flags) |flag| addMacro(editor, client, flag, "1");
    if (sampling) {
        editor.addCMacro("EMACS_TRACY_SAMPLING", "1");
        // Keep native CPU samples independent of Lisp/backtrace events.
        // 1 kHz is sufficient to inspect missed 60 Hz deadlines without
        // the high event volume of Tracy's Windows default (8 kHz).
        addMacro(editor, client, "TRACY_SAMPLING_HZ", "1000");
        client.linkSystemLibrary("advapi32", .{ .use_pkg_config = .no });
    } else {
        for ([_][]const u8{ "TRACY_NO_CALLSTACK", "TRACY_NO_SAMPLING", "TRACY_NO_SYSTEM_TRACING" }) |flag|
            addMacro(editor, client, flag, "1");
    }
    client.addCMacro("WINVER", "0x0A00");
    client.addCMacro("_WIN32_WINNT", "0x0a00");
    const impl = if (sampling) b.path("nt/zig/tracy-sampling-client.cpp") else public.path(b, "TracyClient.cpp");
    client.addCSourceFile(.{ .file = impl, .flags = &.{"-std=c++20"} });
    client.addIncludePath(public);
    client.addCSourceFile(.{ .file = b.path("nt/zig/tracy-connection.cpp"), .flags = &.{"-std=c++20"} });
    for ([_][]const u8{ "ws2_32", "dbghelp", "secur32" }) |name|
        client.linkSystemLibrary(name, .{ .use_pkg_config = .no });
    editor.linkLibrary(b.addLibrary(.{ .name = "tracy-client", .root_module = client, .linkage = .static }));
    editor.addCMacro("EMACS_TRACY", "1");
    editor.addIncludePath(public);
    editor.addCSourceFile(.{ .file = b.path("src/emacs-tracy.c"), .flags = &.{"-std=gnu17"} });
}

fn addMacro(editor: *std.Build.Module, client: *std.Build.Module, name: []const u8, value: []const u8) void {
    editor.addCMacro(name, value);
    client.addCMacro(name, value);
}
