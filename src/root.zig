//! The Zig client of the Exponential content REST API (`/api/content/v1`), generated from the kernel's headless
//! contract (OpenAPI 3.1, `schema/exponential-core.openapi.json`).
//!
//! ```zig
//! const exponentialcms = @import("exponentialcms");
//!
//! var client = try exponentialcms.Client.init(gpa, io, .{
//!     .base_url = "https://www.example.com/api/content/v1",
//!     .language = "eng-GB",
//! });
//! defer client.deinit();
//!
//! const page = try client.listChildren(2, .{ .limit = 10, .sort = .PUBLISHED });
//! defer page.deinit();
//! for (page.value.items) |item| std.debug.print("{d} {s}\n", .{ item.id, item.name });
//! ```

const std = @import("std");
const transport = @import("transport.zig");

/// The value types of the contract.
pub const models = @import("models.zig");
/// The parameter structs of the operations (`ListChildrenParams` ...).
pub const operations = @import("client.zig");

pub const Client = operations.Client;
pub const Options = transport.Options;
pub const Error = transport.Error;
pub const InitError = transport.InitError;
pub const Response = transport.Response;
pub const Meta = transport.Meta;
pub const Diagnostics = transport.Diagnostics;

/// The version of this client.
pub const version = transport.version;
/// The `User-Agent` of every request unless `Options.user_agent` sets another.
pub const default_user_agent = transport.default_user_agent;
/// The schema hash of the contract this client was generated from; compare `Meta.schemaMatches()`.
pub const schema_hash = models.schema_hash;

/// Resolves a URL alias (`/about/company`) to its content. The alias is sent as `urlAlias` and as the deprecated
/// `path`: a kernel before the 6.0.15 contract knows only `path`, a current one takes `urlAlias` when both are sent.
pub fn resolve(client: *Client, alias: []const u8, params: operations.ResolvePathParams) Error!Response(models.Content) {
    var given = params;
    given.url_alias = alias;
    given.path = alias;
    return client.resolvePath(given);
}

/// The error of `fieldAs` when the field is not a `T`.
pub const FieldError = std.json.ParseFromValueError;

/// Reads the field `name` of a content as a value type of the contract (`models.Image`, `models.RichText`,
/// `[]const models.ContentReference` ...) or any type std.json can parse; null when the content has no such
/// field or it is null. What it allocates comes from `allocator` (`response.arena.allocator()` frees it with the
/// response).
pub fn fieldAs(comptime T: type, allocator: std.mem.Allocator, content: models.Content, name: []const u8) FieldError!?T {
    const fields = switch (content.fields) {
        .object => |object| object,
        else => return null,
    };
    const value = fields.get(name) orelse return null;
    if (value == .null) return null;
    return try std.json.parseFromValueLeaky(T, allocator, value, .{ .ignore_unknown_fields = true });
}

test {
    std.testing.refAllDecls(@This());
    _ = transport;
}

test "the address of a request encodes the path and the query and adds the client defaults" {
    const allocator = std.testing.allocator;
    var client = try Client.init(allocator, std.testing.io, .{
        .base_url = "https://www.example.com/api/content/v1/",
        .language = "ger-DE",
        .image_aliases = "original,large",
    });
    defer client.deinit();
    const address = try client.core.url(allocator, .{
        .operation = "getContentByRemoteId",
        .path = &.{ "content", "remote", "a b/c" },
        .query = &.{.{ .name = "lang", .value = "eng-GB" }},
        .accepts_language = true,
        .accepts_image_aliases = true,
    });
    defer allocator.free(address);
    try std.testing.expectEqualStrings(
        "https://www.example.com/api/content/v1/content/remote/a%20b%2Fc?lang=eng-GB&imageAliases=original%2Clarge",
        address,
    );
}

test "the base URL must be an http or https address" {
    try std.testing.expectError(error.InvalidUrl, transport.checkBaseUrl("ftp://www.example.com/api"));
    try std.testing.expectError(error.InvalidUrl, transport.checkBaseUrl("not a url"));
    try std.testing.expectError(error.InvalidUrl, transport.checkBaseUrl("https://www.example.com/api?x=1"));
    try std.testing.expectEqualStrings("http://localhost:8080/api", try transport.checkBaseUrl(" http://localhost:8080/api// "));
}

test "an error status is an error of the set" {
    try std.testing.expect(transport.statusError(404, null) == error.NotFound);
    try std.testing.expect(transport.statusError(429, null) == error.RateLimited);
    try std.testing.expect(transport.statusError(502, null) == error.ServerError);
    try std.testing.expect(transport.statusError(418, null) == error.UnexpectedStatus);
}
