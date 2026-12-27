//! The client against the mock of the API (tests/mock_server.py): `zig build test -Dmock-url=http://127.0.0.1:<port>`.
//! Without -Dmock-url these tests are skipped; the decoding tests run always.

const std = @import("std");
const exponentialcms = @import("exponentialcms");
const options = @import("test_options");

const testing = std.testing;
const models = exponentialcms.models;

fn mockClient(extra: exponentialcms.Options) !exponentialcms.Client {
    const base = options.mock_url orelse return error.SkipZigTest;
    var settings = extra;
    settings.base_url = try std.fmt.allocPrint(testing.allocator, "{s}/api/content/v1", .{base});
    defer testing.allocator.free(settings.base_url);
    return exponentialcms.Client.init(testing.allocator, testing.io, settings);
}

test "reads the version and the headers of the answer" {
    var client = try mockClient(.{ .base_url = "", .language = "ger-DE" });
    defer client.deinit();
    const version = try client.getVersion(.{});
    defer version.deinit();
    try testing.expectEqual(@as(i64, 1), version.value.api);
    try testing.expectEqualStrings("6.0.15stable", version.value.kernel);
    try testing.expect(version.value.graphql.enabled);
    try testing.expectEqualStrings("\"v1\"", version.meta.etag.?);
    try testing.expectEqualStrings("exp-schema, c57 l59", version.meta.cache_tags.?);
    try testing.expectEqualStrings("req-7", version.meta.request_id.?);
    try testing.expectEqual(@as(?u64, 99), version.meta.rate_limit_remaining);
    try testing.expectEqual(@as(?bool, true), version.meta.schemaMatches());
}

test "lists children with the parameters and the client defaults" {
    var client = try mockClient(.{
        .base_url = "",
        .language = "ger-DE",
        .image_aliases = "original,large",
        .bearer_token = "expk_test",
    });
    defer client.deinit();
    var diagnostics: exponentialcms.Diagnostics = .{};
    defer diagnostics.deinit();
    const page = client.listChildren(2, .{
        .limit = 2,
        .sort = .NAME,
        .order = .DESC,
        .class = "article,folder",
        .depth = 2,
        .diagnostics = &diagnostics,
    }) catch |err| {
        std.debug.print("{s}: {s}\n", .{ @errorName(err), diagnostics.body });
        return err;
    };
    defer page.deinit();
    try testing.expectEqual(@as(usize, 2), page.value.items.len);
    try testing.expectEqual(@as(i64, 42), page.value.total);
    try testing.expectEqualStrings("ZXhwOjk=", page.value.nextCursor.?);
    try testing.expectEqualStrings("Second", page.value.items[1].name);
    try testing.expect(page.value.links.prev == null);

    const a = page.arena.allocator();
    const image = (try exponentialcms.fieldAs(models.Image, a, page.value.items[0], "image")).?;
    try testing.expectEqual(@as(?i64, 800), image.width);
    try testing.expectEqualStrings("large", image.variations[0].alias);
    try testing.expectEqual(@as(i64, 50), image.focalPoint.?.x);
    const related = (try exponentialcms.fieldAs([]const models.ContentReference, a, page.value.items[0], "related")).?;
    try testing.expectEqual(@as(?i64, 62), related[0].mainLocationId);
    const intro = (try exponentialcms.fieldAs(models.RichText, a, page.value.items[0], "intro")).?;
    try testing.expectEqualStrings("Hi", intro.text.?);
    const tag = intro.customTags[0];
    try testing.expectEqualStrings("factbox", tag.name);
    try testing.expectEqualStrings("Facts", tag.attributes[0].value.?);
    try testing.expectEqualStrings("note", tag.children[0].name);
    try testing.expect(tag.children[0].tag == null);
    try testing.expectEqualStrings("Nested", tag.children[0].text.?);
    try testing.expect((try exponentialcms.fieldAs(models.Image, a, page.value.items[0], "empty")) == null);
    try testing.expect((try exponentialcms.fieldAs(models.Image, a, page.value.items[0], "missing")) == null);
}

test "a request language replaces the client language, and a current ETag is not modified" {
    var client = try mockClient(.{ .base_url = "", .language = "ger-DE" });
    defer client.deinit();
    const content = try client.getContent(57, .{ .lang = "eng-GB" });
    defer content.deinit();
    try testing.expectEqualStrings("Hello", content.value.name);
    try testing.expectEqual(@as(i64, 59), content.value.location.?.id);

    var diagnostics: exponentialcms.Diagnostics = .{};
    defer diagnostics.deinit();
    try testing.expectError(error.NotModified, client.getContent(57, .{
        .if_none_match = content.meta.etag.?,
        .diagnostics = &diagnostics,
    }));
    try testing.expectEqual(@as(u16, 304), diagnostics.status);
    try testing.expectEqualStrings("\"v1\"", diagnostics.meta.etag.?);
}

test "path parameters are percent-encoded" {
    var client = try mockClient(.{ .base_url = "" });
    defer client.deinit();
    const content = try client.getContentByRemoteId("a b/c", .{});
    defer content.deinit();
    try testing.expectEqual(@as(i64, 57), content.value.id);
}

test "resolves a path, searches and reads the contract document" {
    var client = try mockClient(.{ .base_url = "" });
    defer client.deinit();
    // the alias as urlAlias and as path (the mock wants both)
    const content = try exponentialcms.resolve(&client, "/about/company", .{});
    defer content.deinit();
    try testing.expectEqualStrings("article", content.value.classIdentifier);

    const page = try client.search("hello world", .{ .parent_location_id = 2, .cursor = "ZXhwOjk=" });
    defer page.deinit();
    try testing.expectEqual(@as(usize, 2), page.value.items.len);

    const document = try client.getOpenApiDocument(.{});
    defer document.deinit();
    try testing.expectEqualStrings("3.1.0", document.value.object.get("openapi").?.string);
}

test "an error answer gives its problem details" {
    var client = try mockClient(.{ .base_url = "" });
    defer client.deinit();
    var diagnostics: exponentialcms.Diagnostics = .{};
    defer diagnostics.deinit();

    try testing.expectError(error.NotFound, client.getContent(999, .{ .diagnostics = &diagnostics }));
    try testing.expectEqual(@as(u16, 404), diagnostics.status);
    try testing.expectEqual(models.ProblemCode.not_found, diagnostics.problem.?.code);
    try testing.expectEqualStrings("No content 999", diagnostics.problem.?.detail.?);
    try testing.expectEqualStrings("req-mock", diagnostics.problem.?.requestId.?);

    try testing.expectError(error.RateLimited, client.getContent(429, .{ .diagnostics = &diagnostics }));
    try testing.expectEqual(@as(?u64, 30), diagnostics.retry_after);

    try testing.expectError(error.BadRequest, client.getContent(400, .{ .diagnostics = &diagnostics }));
    try testing.expectEqual(models.ProblemCode.unknown, diagnostics.problem.?.code);

    try testing.expectError(error.ServerError, client.getContent(502, .{ .diagnostics = &diagnostics }));
    try testing.expect(diagnostics.problem == null);
    try testing.expectEqualStrings("<h1>Bad gateway</h1>", diagnostics.body);

    try testing.expectError(error.InvalidResponse, client.getContent(500, .{ .diagnostics = &diagnostics }));
    try testing.expect(diagnostics.decode_error != null);

    // Without diagnostics the error alone, and nothing leaks.
    try testing.expectError(error.NotFound, client.getContent(999, .{}));
}

test "a POST with a JSON body, a POST without one, and a list parameter" {
    var client = try mockClient(.{ .base_url = "" });
    defer client.deinit();
    var diagnostics: exponentialcms.Diagnostics = .{};
    defer diagnostics.deinit();

    const draft = client.editorialDraftsCreate(57, .{ .body = .{ .fromVersion = 3, .language = "eng-GB" }, .if_match = "\"c57-3\"", .diagnostics = &diagnostics }) catch |err| {
        std.debug.print("{s}: {s}\n", .{ @errorName(err), diagnostics.body });
        return err;
    };
    defer draft.deinit();
    try testing.expectEqual(@as(i64, 4), draft.value.version);
    try testing.expectEqual(models.EditorialVersionStatus.draft, draft.value.status);

    const published = client.editorialDraftsPublish(57, 4, .{ .diagnostics = &diagnostics }) catch |err| {
        std.debug.print("{s}: {s}\n", .{ @errorName(err), diagnostics.body });
        return err;
    };
    defer published.deinit();
    try testing.expectEqual(models.EditorialScheduleResultStatus.published, published.value.status);

    // a list, comma separated, and a 403 problem
    try testing.expectError(error.Forbidden, client.accessCheck(&.{ "content/read", "content/edit" }, .{ .diagnostics = &diagnostics }));
    try testing.expectEqual(@as(u16, 403), diagnostics.status);
    try testing.expectEqual(models.ProblemCode.forbidden, diagnostics.problem.?.code);
}

test "a host that does not answer is a transport failure" {
    var client = try exponentialcms.Client.init(testing.allocator, testing.io, .{ .base_url = "http://127.0.0.1:1/api/content/v1" });
    defer client.deinit();
    var diagnostics: exponentialcms.Diagnostics = .{};
    defer diagnostics.deinit();
    try testing.expectError(error.TransportFailed, client.getVersion(.{ .diagnostics = &diagnostics }));
    try testing.expect(diagnostics.transport_error != null);
}

test "decodes the fixtures of the contract" {
    const content = try std.json.parseFromSlice(models.Content, testing.allocator, @embedFile("fixtures/content.json"), .{ .ignore_unknown_fields = true });
    defer content.deinit();
    try testing.expectEqualStrings("9b47a1c2", content.value.remoteId);
    try testing.expectEqual(@as(usize, 2), content.value.languages.len);

    const version = try std.json.parseFromSlice(models.Version, testing.allocator, @embedFile("fixtures/version.json"), .{ .ignore_unknown_fields = true });
    defer version.deinit();
    try testing.expectEqualStrings("5070c75d4671", version.value.graphql.schemaHash.?);

    const page = try std.json.parseFromSlice(models.ContentPage, testing.allocator, @embedFile("fixtures/page.json"), .{ .ignore_unknown_fields = true });
    defer page.deinit();
    try testing.expectEqual(@as(i64, 2), page.value.limit);
}
