# Changelog

## 0.0.2

- Updated: The client is generated from the kernel's core contract `share/api/exponential-core.openapi.json` (schema
  `32822b8b68a6`, published by se7enxweb/exponential since `d867300022`, before `da5fb4df49c5`), the read API with
  the editorial, media and access feature sets. The scripts take `CONTRACT=core|extended` (default core).
- Added: The operations of the editorial, media and access feature sets: drafts, versions, diff, locks, locations,
  translations, approval, scheduling, preview tokens, uploads, image aliases and focal points, access checks.
- Updated: `GET /resolve` takes `urlAlias`; `path` is deprecated and still accepted.
- Updated: `Content` is one object schema instead of an `allOf`, every cacheable GET takes `If-None-Match`, and
  eztags fields carry `<field>_tags`.
- Added: Every operation of the contract is generated, not only GET: POST, PUT, PATCH and DELETE, with the request
  body as a struct of models (`<OperationId>Body`) sent as JSON without its null fields. List parameters are slices,
  sent comma separated; validation keywords, unions of several shapes and values of several types (as
  `std.json.Value`) and path-level parameters are known to the generator.
- Added: `exponentialcms.resolve()` sends the alias as `urlAlias` and as the deprecated `path` (a kernel before the
  6.0.15 contract knows only `path`).
- Added: `error.UnsupportedRequest` for a DELETE with a body on Zig 0.16, whose std.http.Client cannot send one; Zig
  0.17 sends it.
- Added: Tests: a POST with a JSON body, a POST without one, a comma separated list with a 403 problem, `/resolve`
  with `urlAlias` and `path`.

## 0.0.1

- Added: The Zig client of the content REST API `/api/content/v1`, generated from the kernel's core contract
  (OpenAPI 3.1, schema da5fb4df49c5): a struct for every schema, parsed with std.json, and a method with a parameter
  struct for every operation.
- Added: Transport on std.http.Client with TLS from the standard library, an allocator-aware API (every answer owns
  an arena), an error set for the error answers and `Diagnostics` with the RFC 9457 problem details, `Retry-After`
  and the headers of the answer; 304 for `if_none_match`.
- Added: `build.zig` and `build.zig.zon`, so the client is taken with `zig fetch --save`; Zig 0.17 and 0.16.
- Added: The example `children`, which lists the content below a location page by page.
- Added: CI validates the contract, checks that the generated client is current and formatted, runs the tests against
  a mock of the API with Zig 0.17.1 and 0.16.0 on Linux, macOS and Windows and builds a project that fetches the
  client; the Contract workflow regenerates the client from the kernel's current contract and opens a pull request.
