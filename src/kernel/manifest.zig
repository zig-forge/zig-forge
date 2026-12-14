//! Component manifest: strict parsing and validation (SPEC §6.1).
//!
//! A manifest is a request, not a grant. Validation only checks structural
//! correctness and safe paths; capability approval is an operator action
//! recorded separately in the provider registry.

const std = @import("std");

pub const Capability = struct {
    capability: []const u8,
    major: u32,
    minor: u32 = 0,
};

pub const Protocol = struct {
    major: u32,
    minor: u32 = 0,
};

pub const McpTool = struct {
    name: []const u8,
    description: []const u8 = "",
    /// JSON Schema text for the tool arguments.
    input_schema: []const u8 = "",
};

pub const Ui = struct {
    slots: []const []const u8 = &.{},
};

pub const Manifest = struct {
    manifest_version: u32,
    id: []const u8,
    version: []const u8,
    protocol: Protocol,
    provides: []const Capability,
    requires: []const []const u8 = &.{},
    entrypoint: []const u8,
    transport: []const u8,
    permissions: []const []const u8 = &.{},
    subscriptions: []const []const u8 = &.{},
    data_schema: u32 = 1,
    description: []const u8 = "",
    ui: ?Ui = null,
    /// Tools this component contributes to the MCP gateway. Executed by the
    /// provider through the `mcp.tool.call` method.
    mcp_tools: []const McpTool = &.{},

    pub fn parse(allocator: std.mem.Allocator, bytes: []const u8) !Manifest {
        const manifest = try std.json.parseFromSliceLeaky(Manifest, allocator, bytes, .{
            // Strict: unknown security-relevant fields must not be silently
            // ignored in a manifest.
            .ignore_unknown_fields = false,
            .allocate = .alloc_always,
        });
        try validate(manifest);
        return manifest;
    }

    pub fn load(allocator: std.mem.Allocator, path: []const u8, io: std.Io) !Manifest {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(1024 * 1024));
        return parse(allocator, bytes);
    }

    pub fn validate(m: Manifest) !void {
        if (m.manifest_version != 1) return error.UnsupportedManifestVersion;
        if (!validId(m.id)) return error.InvalidProviderId;
        if (m.version.len == 0) return error.InvalidVersion;
        if (m.protocol.major != 1) return error.UnsupportedProtocol;
        if (!std.mem.eql(u8, m.transport, "unix-jsonrpc")) return error.UnsupportedTransport;
        if (!safeEntrypoint(m.entrypoint)) return error.UnsafeEntrypoint;
        if (m.provides.len == 0) return error.MissingCapability;
        for (m.provides) |c| {
            if (!validId(c.capability)) return error.InvalidCapability;
            if (c.major != 1) return error.UnsupportedProtocol;
        }
        if (m.data_schema == 0) return error.InvalidDataSchema;
    }

    pub fn providesCapability(m: Manifest, capability: []const u8) bool {
        for (m.provides) |c| if (std.mem.eql(u8, c.capability, capability)) return true;
        return false;
    }
};

/// Lowercase dotted identifier. This also guarantees the ID cannot contain a
/// path separator, so derived filesystem paths stay inside the data root.
pub fn validId(id: []const u8) bool {
    if (id.len == 0 or id.len > 128) return false;
    for (id) |ch| {
        if (!(std.ascii.isLower(ch) or std.ascii.isDigit(ch) or ch == '.' or ch == '-' or ch == '_')) return false;
    }
    return !std.mem.startsWith(u8, id, ".") and std.mem.indexOf(u8, id, "..") == null;
}

/// Entrypoints are bare executable names; the operator supplies the resolved
/// executable path at install time. No shell, no traversal, no arguments.
pub fn safeEntrypoint(entry: []const u8) bool {
    if (entry.len == 0 or entry.len > 255) return false;
    if (std.mem.indexOfScalar(u8, entry, '/') != null) return false;
    if (std.mem.indexOfScalar(u8, entry, '\\') != null) return false;
    if (std.mem.eql(u8, entry, ".") or std.mem.eql(u8, entry, "..")) return false;
    for (entry) |ch| if (ch == 0 or ch == ' ' or ch == '\n' or ch == '\r') return false;
    return true;
}

test "manifest validation rejects unsafe input" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ok =
        \\{"manifest_version":1,"id":"example.issues","version":"0.1.0",
        \\"protocol":{"major":1,"minor":0},
        \\"provides":[{"capability":"workitems","major":1,"minor":0}],
        \\"entrypoint":"example-issues","transport":"unix-jsonrpc"}
    ;
    const m = try Manifest.parse(a, ok);
    try std.testing.expect(m.providesCapability("workitems"));
    try std.testing.expectError(error.UnsafeEntrypoint, Manifest.parse(a,
        \\{"manifest_version":1,"id":"x.y","version":"1",
        \\"protocol":{"major":1},"provides":[{"capability":"workitems","major":1}],
        \\"entrypoint":"../../bin/sh","transport":"unix-jsonrpc"}
    ));
    try std.testing.expectError(error.UnsupportedTransport, Manifest.parse(a,
        \\{"manifest_version":1,"id":"x.y","version":"1",
        \\"protocol":{"major":1},"provides":[{"capability":"workitems","major":1}],
        \\"entrypoint":"x","transport":"http"}
    ));
    try std.testing.expectError(error.InvalidProviderId, Manifest.parse(a,
        \\{"manifest_version":1,"id":"x/y","version":"1",
        \\"protocol":{"major":1},"provides":[{"capability":"workitems","major":1}],
        \\"entrypoint":"x","transport":"unix-jsonrpc"}
    ));
}
