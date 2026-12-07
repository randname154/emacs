// SPDX-License-Identifier: GPL-3.0-or-later
const std = @import("std");
const Version = @This();

text: []const u8,
major: u16,
minor: u16,
patch: u16,

pub fn read(b: *std.Build) Version {
    const file = b.root.root_dir.handle.readFileAlloc(b.graph.io, b.pathJoin(&.{ b.root.sub_path, "configure.ac" }), b.allocator, .limited(1 << 20)) catch @panic("unable to read configure.ac");
    const marker = "AC_INIT([GNU Emacs], [";
    const start = (std.mem.indexOf(u8, file, marker) orelse @panic("missing GNU Emacs AC_INIT version")) + marker.len;
    const end = std.mem.indexOfScalarPos(u8, file, start, ']') orelse @panic("unterminated GNU Emacs AC_INIT version");
    const text = file[start..end];
    var parts = std.mem.splitScalar(u8, text, '.');
    const major = component(parts.next() orelse @panic("missing Emacs major version"));
    const minor = component(parts.next() orelse @panic("missing Emacs minor version"));
    const patch = if (parts.next()) |s| component(s) else 0;
    if (parts.next() != null) @panic("unexpected GNU Emacs version");
    return .{ .text = text, .major = major, .minor = minor, .patch = patch };
}

fn component(s: []const u8) u16 {
    return std.fmt.parseInt(u16, s, 10) catch @panic("invalid GNU Emacs version component");
}

pub fn libexec(v: Version, b: *std.Build) []const u8 {
    return b.fmt("libexec/emacs/{s}/x86_64-w64-mingw32", .{v.text});
}

pub fn addResourceValues(v: Version, b: *std.Build, resource: *std.Build.Step.ConfigHeader) void {
    resource.addIdent("comma_version", b.fmt("{d},{d},{d},0", .{ v.major, v.minor, v.patch }));
    resource.addIdent("comma_space_version", b.fmt("{d}, {d}, {d}, 0", .{ v.major, v.minor, v.patch }));
}

pub fn addPaths(v: Version, b: *std.Build) *std.Build.Step.ConfigHeader {
    const paths = b.addConfigHeader(.{
        .style = .{ .autoconf_at = b.path("nt/epaths.nt") },
        .include_path = "epaths.h",
    }, .{
        .CFG = .@"x86_64-w64-mingw32",
        .SRC = .@"..",
    });
    paths.addIdent("VER", v.text);
    return paths;
}
