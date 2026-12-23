//! The part every operation shares: the settings of a client, the address and headers of a request, the
//! exchange on std.http.Client and the reading of the answer.

const std = @import("std");
const builtin = @import("builtin");
const models = @import("models.zig");

const Allocator = std.mem.Allocator;

/// The version of this client.
pub const version = "0.0.2";

/// The `User-Agent` of every request unless `Options.user_agent` sets another.
pub const default_user_agent = "exponentialcms-client-zig/" ++ version;

/// The errors of an operation.
///
/// An answer of the API with an error status is one of the first ten; `Diagnostics` keeps its status, problem
/// details (RFC 9457), body and headers. A failure below HTTP (DNS, TCP, TLS, a broken answer) is
/// `TransportFailed`, with the error of std.http.Client in `Diagnostics.transport_error`.
pub const Error = error{
    /// 304: the ETag given as `if_none_match` is current.
    NotModified,
    /// 400: a parameter is not valid.
    BadRequest,
    /// 401: the key or token is not valid.
    Unauthorized,
    /// 403: not allowed for this user.
    Forbidden,
    /// 404: not there, or not readable by this user.
    NotFound,
    /// 406: the API cannot answer in JSON.
    NotAcceptable,
    /// 429: over the rate limit; `Diagnostics.retry_after` says when to try again.
    RateLimited,
    /// The API is switched off on the installation (problem code `disabled`).
    Disabled,
    /// 5xx: the installation failed.
    ServerError,
    /// Any other status that is not 2xx.
    UnexpectedStatus,
    /// A 2xx answer that is not what the contract says; `Diagnostics.decode_error` and `body` say why.
    InvalidResponse,
    /// The answer is longer than `Options.max_response_bytes`.
    ResponseTooLarge,
    /// The address of the request is not a valid URL.
    InvalidUrl,
    /// A DELETE with a request body: std.http.Client of Zig 0.16 cannot send one (Zig 0.17 can).
    UnsupportedRequest,
    /// The request failed below HTTP; see `Diagnostics.transport_error`.
    TransportFailed,
    /// The std.Io the request runs on canceled it.
    Canceled,
    OutOfMemory,
};

/// The errors of `Client.init`.
pub const InitError = error{
    /// The base URL is not an http or https address with a host and without a query.
    InvalidUrl,
    OutOfMemory,
};

/// The settings of a client. The strings are copied: they need not outlive `init`.
pub const Options = struct {
    /// The API of the installation: `https://www.example.com/api/content/v1`.
    base_url: []const u8,
    /// The translation every content operation reads (`lang`, `eng-GB`) unless a request sets its own;
    /// default: the siteaccess languages in order.
    language: ?[]const u8 = null,
    /// The image aliases every image field lists (`imageAliases`, comma separated) unless a request sets its own.
    image_aliases: ?[]const u8 = null,
    /// A personal API key (`expk_...`, scope `read` or `graphql:read`) or an OAuth2 access token, sent as
    /// `Authorization: Bearer <token>`. Without one (or with an empty one) the requests run as the anonymous user.
    bearer_token: ?[]const u8 = null,
    /// The `User-Agent` of every request.
    user_agent: []const u8 = default_user_agent,
    /// The std.http.Client to send the requests with (proxies, certificates, a pool shared between clients);
    /// by default the client makes its own. One given here is not deinitialized by `Client.deinit`.
    http_client: ?*std.http.Client = null,
    /// The longest answer read, in bytes.
    max_response_bytes: usize = 64 * 1024 * 1024,
};

/// The headers of an answer.
pub const Meta = struct {
    /// The HTTP status.
    status: u16 = 0,
    /// `ETag`: give it as `if_none_match` to get `error.NotModified` while it is current.
    etag: ?[]const u8 = null,
    /// `X-Exponential-Schema`: the schema hash of the contract the answer follows.
    schema_hash: ?[]const u8 = null,
    /// `X-Exponential-Cache-Tags`: the cache tags of the answer, for purging.
    cache_tags: ?[]const u8 = null,
    /// `X-Request-Id`: the id the installation logged the request with.
    request_id: ?[]const u8 = null,
    /// `X-RateLimit-Remaining`.
    rate_limit_remaining: ?u64 = null,
    /// `Retry-After`, in seconds.
    retry_after: ?u64 = null,

    /// Whether the answer follows the contract this client was generated from (`models.schema_hash`); null
    /// when the answer has no `X-Exponential-Schema`.
    pub fn schemaMatches(meta: Meta) ?bool {
        const hash = meta.schema_hash orelse return null;
        return std.mem.eql(u8, hash, models.schema_hash);
    }

    fn read(meta: *Meta, allocator: Allocator, name: []const u8, raw: []const u8) Allocator.Error!void {
        const value = std.mem.trim(u8, raw, " \t");
        if (std.ascii.eqlIgnoreCase(name, "etag")) {
            meta.etag = try allocator.dupe(u8, value);
        } else if (std.ascii.eqlIgnoreCase(name, "x-exponential-schema")) {
            meta.schema_hash = try allocator.dupe(u8, value);
        } else if (std.ascii.eqlIgnoreCase(name, "x-exponential-cache-tags")) {
            meta.cache_tags = try allocator.dupe(u8, value);
        } else if (std.ascii.eqlIgnoreCase(name, "x-request-id")) {
            meta.request_id = try allocator.dupe(u8, value);
        } else if (std.ascii.eqlIgnoreCase(name, "x-ratelimit-remaining")) {
            meta.rate_limit_remaining = std.fmt.parseInt(u64, value, 10) catch null;
        } else if (std.ascii.eqlIgnoreCase(name, "retry-after")) {
            meta.retry_after = std.fmt.parseInt(u64, value, 10) catch null;
        }
    }
};

/// The value of an answer and its headers. Everything in it lives until `deinit()`.
pub fn Response(comptime T: type) type {
    return struct {
        value: T,
        meta: Meta,
        arena: *std.heap.ArenaAllocator,

        /// Frees the value and the headers.
        pub fn deinit(response: @This()) void {
            freeArena(response.arena);
        }
    };
}

/// What went wrong with the last request that was given it: the status, problem details, body and headers of an
/// error answer, or the error below HTTP. Reused across requests; `deinit()` once at the end.
pub const Diagnostics = struct {
    /// The HTTP status; 0 when no answer came.
    status: u16 = 0,
    /// The problem details of the answer, when it had them.
    problem: ?models.Problem = null,
    /// `Retry-After` in seconds (429, 503).
    retry_after: ?u64 = null,
    /// The body of the answer.
    body: []const u8 = "",
    /// The headers of the answer.
    meta: Meta = .{},
    /// The error of std.http.Client for `error.TransportFailed`.
    transport_error: ?anyerror = null,
    /// The error of std.json for `error.InvalidResponse`.
    decode_error: ?anyerror = null,
    arena: ?*std.heap.ArenaAllocator = null,

    /// Frees what the last request left here and empties it.
    pub fn deinit(diagnostics: *Diagnostics) void {
        if (diagnostics.arena) |arena| freeArena(arena);
        diagnostics.* = .{};
    }
};

/// One query parameter of a request.
pub const Pair = struct {
    name: []const u8,
    value: []const u8,
};

/// The query parameters of a request, at most `capacity`.
pub fn Query(comptime capacity: usize) type {
    return struct {
        pairs: [capacity]Pair = undefined,
        len: usize = 0,

        pub fn add(query: *@This(), name: []const u8, value: []const u8) void {
            query.pairs[query.len] = .{ .name = name, .value = value };
            query.len += 1;
        }

        pub fn slice(query: *const @This()) []const Pair {
            return query.pairs[0..query.len];
        }
    };
}

/// One request of an operation, as a generated method describes it.
pub const Spec = struct {
    operation: []const u8,
    method: std.http.Method = .GET,
    /// The request body, JSON; null sends none.
    body: ?[]const u8 = null,
    /// The path segments below the base URL, not encoded.
    path: []const []const u8,
    query: []const Pair,
    if_none_match: ?[]const u8 = null,
    /// `If-Match`: the ETag a write is about; 412 when it changed since.
    if_match: ?[]const u8 = null,
    accepts_language: bool = false,
    accepts_image_aliases: bool = false,
};

/// A value as the JSON of a request body, without its null fields. The caller frees it.
pub fn jsonBody(allocator: Allocator, value: anytype) Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(allocator, value, .{ .emit_null_optional_fields = false });
}

/// The values of a list parameter, comma separated (style form, explode false). The caller frees it.
pub fn joinList(allocator: Allocator, values: anytype) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (values, 0..) |value, i| {
        if (i > 0) try out.append(allocator, ',');
        if (@TypeOf(value) == i64) {
            var text: [20]u8 = undefined;
            try out.appendSlice(allocator, formatInt(&text, value));
        } else {
            try out.appendSlice(allocator, value);
        }
    }
    return out.toOwnedSlice(allocator);
}

/// Whether std.http.Client sends a body with a DELETE (Zig 0.17 and later).
const delete_body_supported = builtin.zig_version.order(.{ .major = 0, .minor = 17, .patch = 0 }) != .lt;

/// An integer as decimal text in `buffer`.
pub fn formatInt(buffer: *[20]u8, value: i64) []const u8 {
    return std.fmt.bufPrint(buffer, "{d}", .{value}) catch unreachable;
}

const parse_options: std.json.ParseOptions = .{
    .ignore_unknown_fields = true,
    .allocate = .alloc_if_needed,
};

fn freeArena(arena: *std.heap.ArenaAllocator) void {
    const child = arena.child_allocator;
    arena.deinit();
    child.destroy(arena);
}

/// The settings and the HTTP client of a `Client`.
pub const Core = struct {
    allocator: Allocator,
    http: *std.http.Client,
    owns_http: bool,
    strings: std.heap.ArenaAllocator,
    base_url: []const u8,
    language: ?[]const u8,
    image_aliases: ?[]const u8,
    authorization: ?[]const u8,
    user_agent: []const u8,
    max_response_bytes: usize,

    pub fn init(allocator: Allocator, io: std.Io, options: Options) InitError!Core {
        var strings = std.heap.ArenaAllocator.init(allocator);
        errdefer strings.deinit();
        const a = strings.allocator();
        const base_url = try a.dupe(u8, try checkBaseUrl(options.base_url));
        const language = if (nonEmpty(options.language)) |value| try a.dupe(u8, value) else null;
        const image_aliases = if (nonEmpty(options.image_aliases)) |value| try a.dupe(u8, value) else null;
        const authorization = if (nonEmpty(options.bearer_token)) |token|
            try std.fmt.allocPrint(a, "Bearer {s}", .{token})
        else
            null;
        if (authorization) |value| try checkHeaderValue(value);
        const user_agent = try a.dupe(u8, options.user_agent);
        try checkHeaderValue(user_agent);
        var owns_http = false;
        const http = options.http_client orelse http: {
            const made = try allocator.create(std.http.Client);
            made.* = .{ .allocator = allocator, .io = io };
            owns_http = true;
            break :http made;
        };
        return .{
            .allocator = allocator,
            .http = http,
            .owns_http = owns_http,
            .strings = strings,
            .base_url = base_url,
            .language = language,
            .image_aliases = image_aliases,
            .authorization = authorization,
            .user_agent = user_agent,
            .max_response_bytes = options.max_response_bytes,
        };
    }

    pub fn deinit(core: *Core) void {
        if (core.owns_http) {
            core.http.deinit();
            core.allocator.destroy(core.http);
        }
        core.strings.deinit();
        core.* = undefined;
    }

    /// The address of a request: the base URL, the path segments (each percent-encoded) and the query, with the
    /// client's language and image aliases when the operation takes them and the request sets none.
    pub fn url(core: *const Core, allocator: Allocator, spec: Spec) Allocator.Error![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        try out.appendSlice(allocator, core.base_url);
        for (spec.path) |segment| {
            try out.append(allocator, '/');
            try percentEncode(&out, allocator, segment);
        }
        var first = true;
        for (spec.query) |pair| try addPair(&out, allocator, &first, pair.name, pair.value);
        if (spec.accepts_language and !has(spec.query, "lang")) {
            if (core.language) |value| try addPair(&out, allocator, &first, "lang", value);
        }
        if (spec.accepts_image_aliases and !has(spec.query, "imageAliases")) {
            if (core.image_aliases) |value| try addPair(&out, allocator, &first, "imageAliases", value);
        }
        return out.toOwnedSlice(allocator);
    }

    /// Sends a request and reads its answer as a `T`.
    pub fn execute(core: *Core, comptime T: type, spec: Spec, diagnostics: ?*Diagnostics) Error!Response(T) {
        if (diagnostics) |d| d.deinit();
        const arena = try core.allocator.create(std.heap.ArenaAllocator);
        arena.* = std.heap.ArenaAllocator.init(core.allocator);
        var kept = false;
        defer if (!kept) freeArena(arena);
        const a = arena.allocator();

        const address = try core.url(a, spec);
        const uri = std.Uri.parse(address) catch return error.InvalidUrl;

        var extra: [3]std.http.Header = undefined;
        var extra_len: usize = 0;
        extra[extra_len] = .{ .name = "Accept", .value = "application/json, application/problem+json" };
        extra_len += 1;
        if (spec.if_none_match) |value| {
            extra[extra_len] = .{ .name = "If-None-Match", .value = value };
            extra_len += 1;
        }
        if (spec.if_match) |value| {
            extra[extra_len] = .{ .name = "If-Match", .value = value };
            extra_len += 1;
        }
        var request_options: std.http.Client.RequestOptions = .{
            .headers = .{ .user_agent = .{ .override = core.user_agent } },
            .extra_headers = extra[0..extra_len],
        };
        if (spec.body != null) request_options.headers.content_type = .{ .override = "application/json" };
        if (spec.body != null and !spec.method.requestHasBody() and !delete_body_supported) return error.UnsupportedRequest;
        if (core.authorization) |value| {
            // The token goes to the host of the base URL only: with one, a redirect is not followed (it comes
            // back as error.UnexpectedStatus with its status in the diagnostics), so the token never
            // reaches another host.
            request_options.headers.authorization = .{ .override = value };
            request_options.redirect_behavior = .unhandled;
        }

        var request = core.http.request(spec.method, uri, request_options) catch |err| return transportFailure(diagnostics, err);
        defer request.deinit();
        if (spec.body) |text| {
            const payload = try a.dupe(u8, text);
            request.sendBodyComplete(payload) catch |err| return transportFailure(diagnostics, err);
        } else if (spec.method.requestHasBody()) {
            // a POST, PUT or PATCH without a body: Content-Length 0
            var none: [0]u8 = .{};
            request.sendBodyComplete(&none) catch |err| return transportFailure(diagnostics, err);
        } else {
            request.sendBodiless() catch |err| return transportFailure(diagnostics, err);
        }
        var redirect_buffer: [8 * 1024]u8 = undefined;
        var response = request.receiveHead(&redirect_buffer) catch |err| return transportFailure(diagnostics, err);

        // The status from the status line Head.parse checked ("HTTP/1.1 200 ..."): the same on every Zig release,
        // where the conversion of the status enum is not.
        var meta: Meta = .{ .status = std.fmt.parseInt(u16, response.head.bytes[9..12], 10) catch 0 };
        var headers = response.head.iterateHeaders();
        while (headers.next()) |header| try meta.read(a, header.name, header.value);

        // 304 and 204 end at the empty line after the headers. std.http.Client returns them without a body
        // reader, and reading or discarding a body would wait for the server to close the connection: mark the
        // answer complete so the connection goes back to the pool.
        if (meta.status == 304 or meta.status == 204) {
            request.reader.state = .ready;
            return core.finish(T, arena, &kept, meta, "", diagnostics);
        }

        const decompress_buffer: []u8 = switch (response.head.content_encoding) {
            .identity => &.{},
            .zstd => try a.alloc(u8, std.compress.zstd.default_window_len),
            .deflate, .gzip => try a.alloc(u8, std.compress.flate.max_window_len),
            .compress => return transportFailure(diagnostics, error.UnsupportedCompressionMethod),
        };
        var transfer_buffer: [64]u8 = undefined;
        var decompress: std.http.Decompress = undefined;
        const reader = response.readerDecompressing(&transfer_buffer, &decompress, decompress_buffer);
        const body = reader.allocRemaining(a, .limited(core.max_response_bytes)) catch |err| {
            const any: anyerror = err;
            if (any == error.StreamTooLong) return error.ResponseTooLarge;
            if (any == error.OutOfMemory) return error.OutOfMemory;
            if (response.bodyErr()) |body_error| return transportFailure(diagnostics, body_error);
            return transportFailure(diagnostics, err);
        };

        return core.finish(T, arena, &kept, meta, body, diagnostics);
    }

    /// The value of a 2xx answer, or the error of any other with its diagnostics.
    fn finish(core: *Core, comptime T: type, arena: *std.heap.ArenaAllocator, kept: *bool, meta: Meta, body: []const u8, diagnostics: ?*Diagnostics) Error!Response(T) {
        _ = core;
        const a = arena.allocator();
        if (meta.status >= 200 and meta.status < 300) {
            const value = std.json.parseFromSliceLeaky(T, a, body, parse_options) catch |err| {
                const any: anyerror = err;
                if (any == error.OutOfMemory) return error.OutOfMemory;
                if (diagnostics) |d| {
                    kept.* = true;
                    d.* = .{ .arena = arena, .status = meta.status, .body = body, .meta = meta, .decode_error = err };
                }
                return error.InvalidResponse;
            };
            kept.* = true;
            return .{ .value = value, .meta = meta, .arena = arena };
        }

        const problem: ?models.Problem = if (meta.status == 304)
            null
        else
            std.json.parseFromSliceLeaky(models.Problem, a, body, parse_options) catch null;
        if (diagnostics) |d| {
            kept.* = true;
            d.* = .{
                .arena = arena,
                .status = meta.status,
                .problem = problem,
                .retry_after = meta.retry_after,
                .body = body,
                .meta = meta,
            };
        }
        return statusError(meta.status, problem);
    }
};

/// The error of an answer with an error status.
pub fn statusError(status: u16, problem: ?models.Problem) Error {
    if (problem) |p| {
        if (p.code == .disabled) return error.Disabled;
    }
    return switch (status) {
        304 => error.NotModified,
        400 => error.BadRequest,
        401 => error.Unauthorized,
        403 => error.Forbidden,
        404 => error.NotFound,
        406 => error.NotAcceptable,
        429 => error.RateLimited,
        500...599 => error.ServerError,
        else => error.UnexpectedStatus,
    };
}

fn transportFailure(diagnostics: ?*Diagnostics, err: anyerror) Error {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    if (err == error.Canceled) return error.Canceled;
    if (diagnostics) |d| d.transport_error = err;
    return error.TransportFailed;
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const text = std.mem.trim(u8, value orelse return null, " \t\r\n");
    return if (text.len == 0) null else text;
}

fn checkHeaderValue(value: []const u8) InitError!void {
    for (value) |c| {
        if (c == '\r' or c == '\n' or c == 0) return error.InvalidUrl;
    }
}

/// The base URL without trailing slashes; an error when it is not an http or https address with a host and
/// without a query or fragment.
pub fn checkBaseUrl(raw: []const u8) InitError![]const u8 {
    var text = std.mem.trim(u8, raw, " \t\r\n");
    const uri = std.Uri.parse(text) catch return error.InvalidUrl;
    if (!std.ascii.eqlIgnoreCase(uri.scheme, "http") and !std.ascii.eqlIgnoreCase(uri.scheme, "https"))
        return error.InvalidUrl;
    if (uri.host == null or uri.query != null or uri.fragment != null) return error.InvalidUrl;
    if (uri.host.?.isEmpty()) return error.InvalidUrl;
    while (text.len > 0 and text[text.len - 1] == '/') text = text[0 .. text.len - 1];
    return text;
}

fn has(query: []const Pair, name: []const u8) bool {
    for (query) |pair| {
        if (std.mem.eql(u8, pair.name, name)) return true;
    }
    return false;
}

fn addPair(out: *std.ArrayList(u8), allocator: Allocator, first: *bool, name: []const u8, value: []const u8) Allocator.Error!void {
    try out.append(allocator, if (first.*) '?' else '&');
    first.* = false;
    try percentEncode(out, allocator, name);
    try out.append(allocator, '=');
    try percentEncode(out, allocator, value);
}

/// Percent-encodes everything but the unreserved characters of RFC 3986.
fn percentEncode(out: *std.ArrayList(u8), allocator: Allocator, text: []const u8) Allocator.Error!void {
    const hex = "0123456789ABCDEF";
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '.' or c == '_' or c == '~') {
            try out.append(allocator, c);
        } else {
            try out.appendSlice(allocator, &.{ '%', hex[c >> 4], hex[c & 15] });
        }
    }
}
