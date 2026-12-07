// SPDX-License-Identifier: GPL-3.0-or-later
// Based on GNU Emacs build recipes and generators.
// Copyright (C) 1994-2025 Free Software Foundation, Inc.
// Native ports of admin/unidata/{blocks,emoji-zwj}.awk.
const std = @import("std");
const A = std.mem.Allocator;
const Bytes = std.Io.Writer.Allocating;

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r");
}
fn contains(s: []const u8, choices: []const u8) bool {
    var it = std.mem.splitScalar(u8, choices, '|');
    while (it.next()) |item| if (std.mem.indexOf(u8, s, item) != null) return true;
    return false;
}
fn alias(a: A, name: []const u8) !?[]const u8 {
    var s = try std.ascii.allocLowerString(a, name);
    const rules = [_][2][]const u8{
        .{ "ipa extensions", "phonetic" },
        .{ "common indic number forms", "north-indic-number" },
        .{ "cjk strokes|cjk symbols and punctuation|halfwidth and fullwidth forms|yijing hexagram symbols", "cjk-misc" },
        .{ "letterlike symbols|number forms|miscellaneous technical|control pictures|optical character recognition|enclosed alphanumerics|box drawing|block elements|miscellaneous symbols|symbols for legacy computing|for symbols", "symbol" },
        .{ "latin|spacing modifier|tone letters|alphabetic presentation", "latin" },
        .{ "cjk|enclosed ideograph|kangxi", "han" },
        .{ "arabic|rumi num", "arabic" },
        .{ "cuneiform", "cuneiform" },
        .{ "mathematical alphanumeric symbol", "mathematical" },
        .{ "punctuation|mathematical|arrows|currency|superscript|small form variants|geometric|dingbats|enclosed|alchemical|pictograph|emoticon|transport", "symbol" },
        .{ "canadian aboriginal", "canadian-aboriginal" },
        .{ "katakana|hiragana", "kana" },
        .{ "myanmar", "burmese" },
        .{ "hangul", "hangul" },
        .{ "khmer", "khmer" },
        .{ "braille", "braille" },
        .{ "yi ", "yi" },
        .{ "surrogates|private use|variation selectors|specials|tags", "" },
        .{ "linear b", "linear-b" },
        .{ "aramaic", "aramaic" },
        .{ "duployan|shorthand", "duployan-shorthand" },
        .{ "sutton signwriting", "sutton-sign-writing" },
        .{ "sinhala archaic number", "sinhala" },
        .{ "tangut components", "tangut" },
    };
    if (contains(s, "for symbols")) return "symbol";
    if (std.mem.startsWith(u8, s, "greek")) return "greek";
    if (std.mem.startsWith(u8, s, "coptic")) return "coptic";
    if (contains(s, "combining") and contains(s, " marks")) return "latin";
    for (rules) |rule| if (contains(s, rule[0])) return if (rule[1].len == 0) null else rule[1];
    if (std.mem.startsWith(u8, s, "small ")) s = s[6..];
    if (std.mem.startsWith(u8, s, "new ")) s = s[4..];
    for ([_][]const u8{ " extended", " extension", " supplement" }) |word|
        if (std.mem.indexOf(u8, s, word)) |i| {
            s = s[0..i];
        };
    for ([_][]const u8{ "numbers", "numerals", "symbols" }) |word| {
        if (std.mem.indexOf(u8, s, word)) |i| {
            const end = i + word.len - 1;
            std.mem.copyForwards(u8, s[end..], s[end + 1 ..]);
            s = s[0 .. s.len - 1];
        }
    }
    for ([_][]const u8{ " characters", " hieroglyphs", " cursive", " hieroglyph format controls" }) |word|
        if (std.mem.endsWith(u8, s, word)) {
            s = s[0 .. s.len - word.len];
        };
    if (std.mem.endsWith(u8, s, "forms") or std.mem.endsWith(u8, s, "tiles")) s = s[0 .. s.len - 1];
    std.mem.replaceScalar(u8, s, ' ', '-');
    return s;
}
fn read(a: A, io: std.Io, dir: std.Io.Dir, name: []const u8) ![]const u8 {
    return dir.readFileAlloc(io, try std.fmt.allocPrint(a, "admin/unidata/{s}.txt", .{name}), a, .limited(32 << 20));
}
fn row(out: *Bytes, lo: u32, hi: u32, s: []const u8) !void {
    try out.writer.print("    (#x{X:0>4} #x{X:0>4} {s})\n", .{ lo, hi, s });
}
pub fn generate(a: A, io: std.Io, dir: std.Io.Dir, stage: std.Io.Dir) !void {
    var out: Bytes = .init(a);
    try out.writer.writeAll(";;; charscript.el --- generated -*- lexical-binding: t -*-\n(let (script-list)\n  (dolist (elt '(\n");
    for ([_][]const u8{ "Blocks", "emoji-data" }) |file| {
        const emoji = std.mem.eql(u8, file, "emoji-data");
        var lines = std.mem.tokenizeScalar(u8, try read(a, io, dir, file), '\n');
        while (lines.next()) |line| {
            if (line[0] == '#') continue;
            const sep = std.mem.indexOfScalar(u8, line, ';') orelse continue;
            const tail = trim(line[sep + 1 ..]);
            if (emoji and !std.mem.startsWith(u8, tail, "Emoji_Presentation ")) continue;
            const key = if (emoji) "emoji" else (try alias(a, tail)) orelse continue;
            const token = trim(line[0..sep]);
            var halves = std.mem.splitSequence(u8, token, "..");
            const lo_str = halves.next().?;
            const lo = try std.fmt.parseInt(u32, lo_str, 16);
            const hi = try std.fmt.parseInt(u32, halves.next() orelse lo_str, 16);
            if (emoji) {
                try row(&out, lo, hi, key);
                continue;
            }
            switch (lo) {
                0x80 => try row(&out, 0xa0, hi, key),
                0x370 => {
                    try row(&out, lo, 0x3e1, key);
                    try row(&out, 0x3e2, 0x3ef, "coptic");
                    try row(&out, 0x3f0, hi, key);
                },
                0xfb00 => {
                    try row(&out, lo, 0xfb06, key);
                    try row(&out, 0xfb13, 0xfb17, "armenian");
                    try row(&out, 0xfb1d, hi, "hebrew");
                },
                0xff00 => {
                    try row(&out, lo, 0xff60, key);
                    try row(&out, 0xff61, 0xff9f, "kana");
                    try row(&out, 0xffa0, 0xffdf, "hangul");
                    try row(&out, 0xffe0, hi, key);
                },
                else => try row(&out, lo, hi, key),
            }
        }
    }
    try row(&out, 0xfe0f, 0xfe0f, "emoji");
    try out.writer.writeAll("    ))\n    (set-char-table-range char-script-table (cons (car elt) (nth 1 elt)) (nth 2 elt))\n    (unless (memq (nth 2 elt) script-list) (push (nth 2 elt) script-list)))\n  (set-char-table-extra-slot char-script-table 0 (nreverse script-list)))\n(provide 'charscript)\n");
    try stage.writeFile(io, .{ .sub_path = "lisp/international/charscript.el", .data = out.written() });
    out = .init(a);
    var groups: std.StringArrayHashMapUnmanaged(Bytes) = .empty;
    for ([_][]const u8{ "emoji-zwj-sequences", "emoji-sequences" }) |file| {
        var lines = std.mem.tokenizeScalar(u8, try read(a, io, dir, file), '\n');
        while (lines.next()) |line| {
            if (line[0] == '#') continue;
            const sep = std.mem.indexOfScalar(u8, line, ';') orelse continue;
            if (!contains(line[sep + 1 ..], "RGI_Emoji_ZWJ_Sequence|RGI_Emoji_Modifier_Sequence")) continue;
            var chars = std.mem.tokenizeAny(u8, line[0..sep], " \t");
            const first = chars.next() orelse continue;
            const result = try groups.getOrPut(a, first);
            if (!result.found_existing) result.value_ptr.* = .init(a);
            const w = &result.value_ptr.writer;
            try w.print("    \"\\N{{U+{s}}}", .{first});
            while (chars.next()) |cp| try w.print("\\N{{U+{s}}}", .{cp});
            try w.writeAll("\"\n");
        }
    }
    try out.writer.writeAll(";;; emoji-zwj.el --- generated -*- lexical-binding: t -*-\n(eval-when-compile (require 'regexp-opt))\n(setq auto-composition-emoji-eligible-codepoints '(#x261D #x26F9 #x270C #x270D #x2764 #x1F3CB #x1F3CC #x1F3F3 #x1F3F4 #x1F441 #x1F574 #x1F575 #x1F590))\n(dolist (elt (eval-when-compile `(\n");
    for (groups.keys(), groups.values()) |first, *g| try out.writer.print("  (#x{s} . ,(regexp-opt '(\n{s}    \"\\N{{U+{s}}}\\N{{U+FE0E}}\" \"\\N{{U+{s}}}\\N{{U+FE0F}}\")))\n", .{ first, g.written(), first, first });
    try out.writer.writeAll(
        \\  )))
        \\  (set-char-table-range composition-function-table (car elt)
        \\    (nconc (char-table-range composition-function-table (car elt))
        \\           (list (vector (cdr elt) 0 #'compose-gstring-for-graphic)))))
        \\(set-char-table-range composition-function-table '(#x1F1E6 . #x1F1FF)
        \\  (nconc (char-table-range composition-function-table '(#x1F1E6 . #x1F1FF))
        \\         (list (vector "[\U0001F1E6-\U0001F1FF][\U0001F1E6-\U0001F1FF]" 0 #'compose-gstring-for-graphic))))
        \\(set-char-table-range composition-function-table #x1F3F4
        \\  (nconc (char-table-range composition-function-table #x1F3F4)
        \\         (list (vector "\U0001F3F4\U000E0067\U000E0062\\(?:\U000E0065\U000E006E\U000E0067\\|\U000E0073\U000E0063\U000E0074\\|\U000E0077\U000E006C\U000E0073\\)\U000E007F" 0 #'compose-gstring-for-graphic))))
        \\(provide 'emoji-zwj)
        \\
    );
    try stage.writeFile(io, .{ .sub_path = "lisp/international/emoji-zwj.el", .data = out.written() });
}
