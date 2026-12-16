//! Lists the content below a location, page by page.
//!
//! ```text
//! zig build children -- https://www.example.com/api/content/v1 [location id, default 2] [language]
//! ```
//!
//! A key in `EXPONENTIAL_API_KEY` is sent as the bearer token; without one the requests run as the anonymous user.

const std = @import("std");
const exponentialcms = @import("exponentialcms");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
    const out = &stdout_writer.interface;

    if (args.len < 2) {
        try out.writeAll("usage: children <base url> [location id] [language]\n");
        try out.flush();
        std.process.exit(2);
    }
    const location = if (args.len > 2) try std.fmt.parseInt(i64, args[2], 10) else 2;

    var client = try exponentialcms.Client.init(gpa, io, .{
        .base_url = args[1],
        .language = if (args.len > 3) args[3] else null,
        .bearer_token = init.environ_map.get("EXPONENTIAL_API_KEY"),
    });
    defer client.deinit();

    var diagnostics: exponentialcms.Diagnostics = .{};
    defer diagnostics.deinit();

    var cursor_storage: std.ArrayList(u8) = .empty;
    defer cursor_storage.deinit(gpa);
    var cursor: ?[]const u8 = null;
    while (true) {
        const page = client.listChildren(location, .{
            .limit = 50,
            .cursor = cursor,
            .diagnostics = &diagnostics,
        }) catch |err| {
            if (diagnostics.problem) |problem| {
                std.debug.print("{s}: {d} {s} ({s})\n", .{ @errorName(err), diagnostics.status, problem.title, problem.detail orelse "" });
            } else {
                std.debug.print("{s}: status {d}\n", .{ @errorName(err), diagnostics.status });
            }
            return err;
        };
        defer page.deinit();
        for (page.value.items) |item| {
            try out.print("{d}\t{s}\t{s}\n", .{ item.id, item.classIdentifier, item.name });
        }
        const next = page.value.nextCursor orelse break;
        cursor_storage.clearRetainingCapacity();
        try cursor_storage.appendSlice(gpa, next);
        cursor = cursor_storage.items;
    }
    try out.flush();
}
