# Changelog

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
