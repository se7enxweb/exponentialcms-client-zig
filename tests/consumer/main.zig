const std = @import("std");
const exponentialcms = @import("exponentialcms");

pub fn main(init: std.process.Init) !void {
    var client = try exponentialcms.Client.init(init.gpa, init.io, .{ .base_url = "https://www.example.com/api/content/v1" });
    defer client.deinit();
    std.debug.print("exponentialcms {s}, schema {s}\n", .{ exponentialcms.version, exponentialcms.schema_hash });
}
