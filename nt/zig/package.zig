// SPDX-License-Identifier: GPL-3.0-or-later
//! Write a portable, deterministic ZIP with no external packager.
const std = @import("std");
const zip = std.zip;
const flate = std.compress.flate;
const Dir = std.Io.Dir;
const Entry = struct {
    name: []const u8,
    method: zip.CompressionMethod,
    compressed_size: u32,
    size: u32,
    crc: u32,
    offset: u32,
};

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    const native_lisp = args.len == 4 and std.mem.eql(u8, args[2], "--native-lisp");
    if (args.len != 3 and !native_lisp) return error.ExpectedInstallRootAndArchivePath;
    var root = try Dir.cwd().openDir(io, args[1], .{});
    defer root.close(io);
    var paths: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "bin", "libexec", "share", "include", "native-lisp" }) |sub| {
        if (std.mem.eql(u8, sub, "native-lisp") and !native_lisp) continue;
        var dir = root.openDir(io, sub, .{ .iterate = true }) catch |err| {
            if (err == error.FileNotFound and std.mem.eql(u8, sub, "include")) continue;
            return err;
        };
        defer dir.close(io);
        var walk = try dir.walk(a);
        defer walk.deinit();
        while (try walk.next(io)) |entry| {
            if (entry.kind != .file or std.mem.endsWith(u8, entry.basename, ".pdb")) continue;
            try paths.append(a, try std.fs.path.join(a, &.{ sub, entry.path }));
        }
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn less(_: void, lhs: []const u8, rhs: []const u8) bool {
            return std.mem.lessThan(u8, lhs, rhs);
        }
    }.less);
    if (paths.items.len >= std.math.maxInt(u16)) return error.TooManyZipMembers;
    const out = try Dir.cwd().createFile(io, args[args.len - 1], .{});
    defer out.close(io);
    var buf: [64 * 1024]u8 = undefined;
    var file_writer = out.writerStreaming(io, &buf);
    const w = &file_writer.interface;
    var offset: u32 = 0;
    var entries: std.ArrayList(Entry) = .empty;
    var compressed = try std.Io.Writer.Allocating.initCapacity(init.gpa, 64 * 1024);
    defer compressed.deinit();
    var window: [flate.max_window_len]u8 = undefined;
    // UTC 1980-01-01 and UTF-8 names. Files larger than 4 GiB are not
    // required by this distribution, and are rejected rather than truncated.
    const date = 33;
    const flags: u16 = 1 << 11;
    for (paths.items) |path| {
        const data = try root.readFileAlloc(io, path, init.gpa, .limited(256 << 20));
        defer init.gpa.free(data);
        const name = try a.dupe(u8, path);
        std.mem.replaceScalar(u8, name, '\\', '/');
        const n = std.math.cast(u16, name.len) orelse return error.ZipPathTooLong;
        const size: u32 = @intCast(data.len);
        const crc = std.hash.Crc32.hash(data);
        // ZIP method 8 uses raw DEFLATE, not a zlib or gzip container.
        compressed.clearRetainingCapacity();
        var deflate = try flate.Compress.init(&compressed.writer, &window, .raw, .default);
        try deflate.writer.writeAll(data);
        try deflate.finish();
        // Incompressible files are smaller as stored entries.
        const encoded = compressed.written();
        const method: zip.CompressionMethod = if (encoded.len < data.len) .deflate else .store;
        const payload = if (method == .deflate) encoded else data;
        const payload_size: u32 = @intCast(payload.len);
        try entries.append(a, .{
            .name = name,
            .method = method,
            .compressed_size = payload_size,
            .size = size,
            .crc = crc,
            .offset = offset,
        });
        const h: zip.LocalFileHeader = .{
            .signature = zip.local_file_header_sig,
            .version_needed_to_extract = 20,
            .flags = @bitCast(flags),
            .compression_method = method,
            .last_modification_time = 0,
            .last_modification_date = date,
            .crc32 = crc,
            .compressed_size = payload_size,
            .uncompressed_size = size,
            .filename_len = n,
            .extra_len = 0,
        };
        try w.writeAll(std.mem.asBytes(&h));
        try w.writeAll(name);
        try w.writeAll(payload);
        offset = try std.math.add(u32, offset, @sizeOf(zip.LocalFileHeader) + @as(u32, n) + payload_size);
    }
    const start = offset;
    for (entries.items) |e| {
        const n: u16 = @intCast(e.name.len);
        const h: zip.CentralDirectoryFileHeader = .{
            .signature = zip.central_file_header_sig,
            .version_made_by = 20,
            .version_needed_to_extract = 20,
            .flags = @bitCast(flags),
            .compression_method = e.method,
            .last_modification_time = 0,
            .last_modification_date = date,
            .crc32 = e.crc,
            .compressed_size = e.compressed_size,
            .uncompressed_size = e.size,
            .filename_len = n,
            .extra_len = 0,
            .comment_len = 0,
            .disk_number = 0,
            .internal_file_attributes = 0,
            .external_file_attributes = 0,
            .local_file_header_offset = e.offset,
        };
        try w.writeAll(std.mem.asBytes(&h));
        try w.writeAll(e.name);
        offset = try std.math.add(u32, offset, @sizeOf(zip.CentralDirectoryFileHeader) + @as(u32, n));
    }
    const count: u16 = @intCast(entries.items.len);
    const end: zip.EndRecord = .{
        .signature = zip.end_record_sig,
        .disk_number = 0,
        .central_directory_disk_number = 0,
        .record_count_disk = count,
        .record_count_total = count,
        .central_directory_size = offset - start,
        .central_directory_offset = start,
        .comment_len = 0,
    };
    try w.writeAll(std.mem.asBytes(&end));
    try w.flush();
}
