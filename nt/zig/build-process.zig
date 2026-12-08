// SPDX-License-Identifier: GPL-3.0-or-later
//! Keep successful build steps quiet on stderr. Zig's Run step treats
//! captured stderr as a warning even if the process exits successfully.
const std = @import("std");
const Env = std.process.Environ.Map;

fn live(env: *const Env) bool {
    return std.mem.eql(u8, env.get("EMACS_ZIG_LIVE_OUTPUT") orelse "", "1");
}

pub fn progress(io: std.Io, env: *const Env, comptime fmt: []const u8, args: anytype) void {
    if (!live(env)) return;
    var buffer: [1024]u8 = undefined;
    var stream = std.Io.File.stdout().writerStreaming(io, &buffer);
    stream.interface.print(fmt, args) catch return;
    stream.interface.flush() catch {};
}

pub fn run(io: std.Io, env: *const Env, cwd: []const u8, argv: []const []const u8, failure: anyerror) !void {
    if (live(env)) {
        var child = try std.process.spawn(io, .{ .argv = argv, .cwd = .{ .path = cwd }, .environ_map = env });
        const term = try child.wait(io);
        if (term == .exited and term.exited == 0) return;
        std.log.err("{s}: {s}: {any}", .{ argv[0], argv[argv.len - 1], term });
    } else {
        const gpa = std.heap.page_allocator;
        const result = try std.process.run(gpa, io, .{
            .argv = argv,
            .cwd = .{ .path = cwd },
            .environ_map = env,
            .stdout_limit = .limited(32 << 20),
            .stderr_limit = .limited(32 << 20),
        });
        defer gpa.free(result.stdout);
        defer gpa.free(result.stderr);
        if (result.term == .exited and result.term.exited == 0) return;
        std.log.err("{s}: {s}: {any}\n{s}{s}", .{ argv[0], argv[argv.len - 1], result.term, result.stdout, result.stderr });
    }
    return failure;
}
