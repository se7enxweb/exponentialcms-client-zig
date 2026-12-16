# exponentialcms-client (Zig)

The Zig client of the [Exponential](https://github.com/se7enxweb/exponential) content REST API
(`/api/content/v1`), generated from the kernel's headless contract: the OpenAPI 3.1 document every installation serves
at `/api/openapi.json` and the kernel keeps as `share/api/exponential-core.openapi.json` (copied to `schema/`, with
its source commit and schema hash in `schema/SOURCE.json`).

Native Zig on the standard library alone: `std.http.Client` for the requests (TLS from `std.crypto.tls`, the system's
root certificates), `std.json` for the answers, an allocator-aware API (every answer owns an arena you free with
`deinit()`), an explicit error set for the error answers and the RFC 9457 problem details in a `Diagnostics`.

Nothing in `src/models.zig` and `src/client.zig` is written by hand: `scripts/generate.sh` generates them from the
contract, and CI fails when the committed code differs from what the contract generates. The Contract workflow takes
the kernel's current contract every day, validates it as OpenAPI 3.1, regenerates the client and opens a pull request.

## Install

Zig 0.17 (the current stable release) and 0.16 are supported and tested on Linux, macOS and Windows.

```sh
zig fetch --save git+https://github.com/se7enxweb/exponentialcms-client-zig#v0.0.1
```

This adds `exponentialcms_client` to the `dependencies` of your `build.zig.zon`. Then, in `build.zig`:

```zig
const client = b.dependency("exponentialcms_client", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("exponentialcms", client.module("exponentialcms"));
```

## Use

```zig
const std = @import("std");
const exponentialcms = @import("exponentialcms");

pub fn main(init: std.process.Init) !void {
    var client = try exponentialcms.Client.init(init.gpa, init.io, .{
        .base_url = "https://www.example.com/api/content/v1",
        .language = "eng-GB",
        .bearer_token = init.environ_map.get("EXPONENTIAL_API_KEY"),
    });
    defer client.deinit();

    const page = try client.listChildren(2, .{ .limit = 10, .sort = .PUBLISHED });
    defer page.deinit();
    for (page.value.items) |item| {
        std.debug.print("{d} {s} ({s})\n", .{ item.id, item.name, item.classIdentifier });
        const image = try exponentialcms.fieldAs(exponentialcms.models.Image, page.arena.allocator(), item, "image");
        if (image) |i| std.debug.print("  image {s}\n", .{i.url orelse ""});
    }

    var diagnostics: exponentialcms.Diagnostics = .{};
    defer diagnostics.deinit();
    if (client.getContent(57, .{ .diagnostics = &diagnostics })) |content| {
        defer content.deinit();
        std.debug.print("{s}\n", .{content.value.name});
    } else |err| switch (err) {
        error.NotFound => std.debug.print("not there, or not readable\n", .{}),
        else => return err,
    }
}
```

- Every operation of the contract is a method of `Client`: the required parameters are arguments, the optional ones
  a struct (`.{}` for none): `limit`, `offset`, `cursor`, `sort`, `order`, `lang`, `image_aliases`,
  `if_none_match`, `diagnostics` ... The parameter structs are in `exponentialcms.operations`.
- A method gives a `Response(T)`: `value` (a struct of `exponentialcms.models`), `meta` (`ETag`,
  `X-Exponential-Schema`, `X-Exponential-Cache-Tags`, `X-Request-Id`, `X-RateLimit-Remaining`, `Retry-After`) and
  the arena both live in; `deinit()` frees them.
- `Client.init` takes the allocator, the `std.Io` the requests run on and `Options`: the base URL, the language and
  image aliases every request reads unless it sets its own, the bearer token (a personal API key `expk_...` or an
  OAuth2 access token; without one the requests run as the anonymous user), the user agent, the longest answer, or
  a `std.http.Client` of your own (proxies, certificates, one connection pool for several clients).
- An error answer is an error of `exponentialcms.Error`: `NotFound`, `Unauthorized`, `Forbidden`, `BadRequest`,
  `RateLimited`, `Disabled`, `ServerError`, `NotModified` (304 to `if_none_match`) ...; a failure below HTTP is
  `TransportFailed`. With a bearer token, redirects are not followed, so the token never goes to another host (a
  3xx is `UnexpectedStatus`). Pass `.diagnostics` to keep the status, the problem details (`code`, `title`, `detail`,
  `requestId`), `retry_after`, the body and the headers.
- The fields of a content are `std.json.Value`s keyed by the attribute identifier; `exponentialcms.fieldAs(T, ...)`
  reads one as a value type of the contract (`models.Image`, `models.RichText`, `models.Price`,
  `[]const models.ContentReference` ...) or any type std.json can parse. Field names are the contract's JSON names
  (`remoteId`, `mainLocationId`).
- A `Client` is not thread-safe; give each thread its own, sharing one `std.http.Client` through `Options.http_client`.

The example lists the content below a location, page by page:

```sh
zig build children -- https://www.example.com/api/content/v1 2 eng-GB
```

Every answer carries the server's schema hash (`X-Exponential-Schema`); `meta.schemaMatches()` compares it with
`exponentialcms.schema_hash`, the hash this client was generated from, to know when the client should be regenerated.

## Tests

`zig build test` runs the unit tests and the decoding of the fixtures. The client tests run against a mock of the API:

```sh
python3 tests/mock_server.py mock-port.txt &
zig build test -Dmock-url=http://127.0.0.1:$(cat mock-port.txt)
```

CI runs them with Zig 0.17.1 and 0.16.0 on Linux, macOS and Windows, runs the example against the mock, and builds a
project that takes the client with `zig fetch --save`.

## Your own classes

This client covers the kernel's core contract: the operations and value types every installation has. A class's
content comes as `Content` with its fields as JSON values. For typed structs of your site's own classes, point the
generator at its document: `scripts/generate.sh` with `schema/exponential-core.openapi.json` replaced by
`https://www.example.com/api/openapi.json`.

## Other clients

The same contract, generated for other platforms. The contract itself is described in the
[headless guides](https://github.com/se7enxweb/exponential/tree/main/doc/eng-us/headless) and on
[eZpedia](https://ezpedia.exponential.earth/en/exp/headless).

- Go: [github.com/se7enxweb/exponentialcms-client-go](https://pkg.go.dev/github.com/se7enxweb/exponentialcms-client-go)
- TypeScript: [@exponentialcms/client-typescript](https://www.npmjs.com/package/@exponentialcms/client-typescript) on npm
- Python: [exponentialcms-client](https://pypi.org/project/exponentialcms-client/) on PyPI
- Dart and Flutter: [exponentialcms_client](https://pub.dev/packages/exponentialcms_client) on pub.dev
- PHP: [se7enxweb/exponentialcms-client-php](https://packagist.org/packages/se7enxweb/exponentialcms-client-php) on Packagist
- Swift and Objective-C: [exponentialcms-client-swift](https://swiftpackageindex.com/se7enxweb/exponentialcms-client-swift) for Swift Package Manager
- C++/Qt (KDE): [exponentialcms-client-qt](https://github.com/se7enxweb/exponentialcms-client-qt)
- Vala/GObject (GNOME): [exponentialcms-client-vala](https://github.com/se7enxweb/exponentialcms-client-vala)
- Haiku: [exponentialcms-client-haiku](https://github.com/se7enxweb/exponentialcms-client-haiku), native C++ on the Network Kit
- Amiga: [exponentialcms-client-amiga](https://github.com/se7enxweb/exponentialcms-client-amiga), AmigaOS 3.x, 4.x and MorphOS
- A Flutter reader app built on the Dart client: [exponentialcms-example-flutter](https://github.com/se7enxweb/exponentialcms-example-flutter)

## Versions

The first version is 0.0.1 (`version` in `build.zig.zon`). A version is a tag `v<version>` on `main` with a GitHub
release; a published version is never changed or replaced. The supported Zig releases are the current stable one and
the one before; they move up in a new version.

## Licensing

MIT OR LGPL-2.1-or-later OR GPL-2.0-or-later, at your choice. See [LICENSING.md](LICENSING.md).
