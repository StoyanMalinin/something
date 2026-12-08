//! What the index could not cover, kept so the server can tell clients: a folder the daemon is
//! not allowed to read (on macOS usually a missing Full Disk Access grant) is silently absent
//! from every search, which looks like a broken search to the user.
//!
//! A rebuild collects into its own tally and replaces the published one only when it succeeds,
//! so a warning does not flicker away while the index is being rebuilt. Everything else
//! (the first walk, rescans, failed watcher updates) records straight into the published one.
const std = @import("std");

/// Unreadable folders kept as examples. The shallowest ones are kept: they say the most.
pub const max_samples = 5;
const max_sample_len = 512;

pub const Tally = struct {
    /// Folders the daemon was not allowed to open
    unreadable: u32 = 0,
    /// Anything else that left part of the index out of date or incomplete
    failed: u32 = 0,
    sampleLens: [max_samples]u16 = @splat(0),
    sampleBytes: [max_samples][max_sample_len]u8 = undefined,
    sampleCount: u8 = 0,

    pub fn isEmpty(self: *const Tally) bool {
        return self.unreadable == 0 and self.failed == 0;
    }

    pub fn sample(self: *const Tally, i: usize) []const u8 {
        return self.sampleBytes[i][0..self.sampleLens[i]];
    }

    fn record(self: *Tally, kind: Kind, path: []const u8) void {
        switch (kind) {
            .unreadable => self.unreadable +|= 1,
            .failed => {
                self.failed +|= 1;
                return;
            },
        }

        const shown = path[0..@min(path.len, max_sample_len)];
        var slot: usize = self.sampleCount;
        if (slot < max_samples) {
            for (0..slot) |i| if (std.mem.eql(u8, self.sample(i), shown)) return;
            self.sampleCount += 1;
        } else {
            // Full: the longest one makes room for a shallower path
            slot = 0;
            for (0..max_samples) |i| {
                if (std.mem.eql(u8, self.sample(i), shown)) return;
                if (self.sampleLens[i] > self.sampleLens[slot]) slot = i;
            }
            if (shown.len >= self.sampleLens[slot]) return;
        }
        @memcpy(self.sampleBytes[slot][0..shown.len], shown);
        self.sampleLens[slot] = @intCast(shown.len);
    }
};

pub const Kind = enum { unreadable, failed };

/// Every folder the daemon was not allowed to open, kept apart from the samples (which are only
/// a few, for showing) so the server can tell when one becomes readable, see server.zig.
/// Bounded so that a tree full of locked folders cannot grow it without end.
pub const max_denied = 1024;
const DeniedList = std.StringArrayHashMapUnmanaged(void);

var gpa: std.mem.Allocator = undefined;
var io: std.Io = undefined;
var mutex: std.Io.Mutex = .init;
var published: Tally = .{};
var pending: Tally = .{};
var deniedPublished: DeniedList = .empty;
var deniedPending: DeniedList = .empty;
var collecting = false;

pub fn init(allocator: std.mem.Allocator, theIo: std.Io) void {
    gpa = allocator;
    io = theIo;
}

fn clearDenied(list: *DeniedList) void {
    for (list.keys()) |path| gpa.free(path);
    list.clearAndFree(gpa);
}

/// Out of memory only leaves the folder unlisted: it is still counted
fn addDenied(list: *DeniedList, path: []const u8) void {
    if (list.count() >= max_denied or list.contains(path)) return;
    const owned = gpa.dupe(u8, path) catch return;
    list.putNoClobber(gpa, owned, {}) catch gpa.free(owned);
}

/// The caller is a rebuild: what it records only replaces the published tally on `end(true)`.
pub fn begin() void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    pending = .{};
    clearDenied(&deniedPending);
    collecting = true;
}

pub fn end(succeeded: bool) void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (succeeded) {
        published = pending;
        clearDenied(&deniedPublished);
        deniedPublished = deniedPending;
        deniedPending = .empty;
    } else clearDenied(&deniedPending);
    collecting = false;
}

pub fn record(kind: Kind, path: []const u8) void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    (if (collecting) &pending else &published).record(kind, path);
    if (kind == .unreadable) addDenied(if (collecting) &deniedPending else &deniedPublished, path);
}

/// The folder `path` could not be opened or read because of `err`
pub fn recordError(path: []const u8, err: anyerror) void {
    record(if (isDenied(err)) .unreadable else .failed, path);
}

/// EPERM (what macOS privacy protection answers with) and EACCES
pub fn isDenied(err: anyerror) bool {
    return err == error.PermissionDenied or err == error.AccessDenied;
}

pub fn snapshot() Tally {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    return published;
}

/// A copy of the denied folders, for the caller to free with `freeDeniedFolders`
pub fn deniedFolders(allocator: std.mem.Allocator) ![][]u8 {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    const paths = try allocator.alloc([]u8, deniedPublished.count());
    var copied: usize = 0;
    errdefer freeDeniedFolders(allocator, paths[0..copied]);
    for (deniedPublished.keys()) |path| {
        paths[copied] = try allocator.dupe(u8, path);
        copied += 1;
    }
    return paths;
}

pub fn freeDeniedFolders(allocator: std.mem.Allocator, paths: [][]u8) void {
    for (paths) |path| allocator.free(path);
    allocator.free(paths);
}

/// Whether `path` was denied when the tree was last read
pub fn isDeniedFolder(path: []const u8) bool {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    return deniedPublished.contains(path);
}

/// `,"issues":{...}` for a response, or nothing when all is well
pub fn writeJson(out: *std.Io.Writer, tally: *const Tally) std.Io.Writer.Error!void {
    if (tally.isEmpty()) return;
    try out.print(",\"issues\":{{\"unreadable\":{d},\"failed\":{d},\"samples\":[", .{ tally.unreadable, tally.failed });
    for (0..tally.sampleCount) |i| {
        if (i > 0) try out.writeAll(",");
        try std.json.Stringify.encodeJsonString(tally.sample(i), .{}, out);
    }
    try out.writeAll("]}");
}

fn resetForTest() void {
    gpa = std.testing.allocator;
    io = std.testing.io;
    published = .{};
    pending = .{};
    clearDenied(&deniedPublished);
    clearDenied(&deniedPending);
    collecting = false;
}

test "keeps the shallowest unreadable folders and counts them all" {
    resetForTest();
    defer resetForTest();

    const deep = [_][]const u8{ "/a/b/c/d", "/a/b/c/e", "/a/b/c/f", "/a/b/c/g", "/a/b/c/h" };
    for (deep) |p| record(.unreadable, p);
    record(.unreadable, "/a/b");
    record(.unreadable, "/a/b"); // the same folder again: counted, not listed twice
    record(.failed, "/x");

    const t = snapshot();
    try std.testing.expectEqual(@as(u32, 7), t.unreadable);
    try std.testing.expectEqual(@as(u32, 1), t.failed);
    try std.testing.expectEqual(@as(u8, max_samples), t.sampleCount);
    var found = false;
    for (0..t.sampleCount) |i| found = found or std.mem.eql(u8, t.sample(i), "/a/b");
    try std.testing.expect(found);
}

test "a rebuild's tally replaces the published one only when it succeeds" {
    resetForTest();
    defer resetForTest();
    record(.unreadable, "/old");

    begin();
    record(.unreadable, "/new1");
    record(.unreadable, "/new2");
    end(false);
    try std.testing.expectEqual(@as(u32, 1), snapshot().unreadable);

    begin();
    record(.failed, "/new");
    end(true);
    const t = snapshot();
    try std.testing.expectEqual(@as(u32, 0), t.unreadable);
    try std.testing.expectEqual(@as(u32, 1), t.failed);
}

test "writes nothing when there are no issues, and escaped JSON when there are" {
    resetForTest();
    defer resetForTest();
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);

    try writeJson(&w, &snapshot());
    try std.testing.expectEqualStrings("", w.buffered());

    record(.unreadable, "/Users/me/\"Library\"");
    try writeJson(&w, &snapshot());
    try std.testing.expectEqualStrings(
        ",\"issues\":{\"unreadable\":1,\"failed\":0,\"samples\":[\"/Users/me/\\\"Library\\\"\"]}",
        w.buffered(),
    );
}

test "lists every denied folder once, apart from the samples, and swaps the list on a rebuild" {
    resetForTest();
    defer resetForTest();

    for ([_][]const u8{ "/a/1", "/a/2", "/a/3", "/a/4", "/a/5", "/a/6", "/a/1" }) |p| record(.unreadable, p);
    record(.failed, "/x");
    {
        const paths = try deniedFolders(std.testing.allocator);
        defer freeDeniedFolders(std.testing.allocator, paths);
        try std.testing.expectEqual(@as(usize, 6), paths.len);
    }
    try std.testing.expect(isDeniedFolder("/a/6"));
    try std.testing.expect(!isDeniedFolder("/x"));

    begin();
    record(.unreadable, "/b");
    end(false);
    try std.testing.expect(isDeniedFolder("/a/1"));
    try std.testing.expect(!isDeniedFolder("/b"));

    begin();
    record(.unreadable, "/b");
    end(true);
    try std.testing.expect(!isDeniedFolder("/a/1"));
    try std.testing.expect(isDeniedFolder("/b"));
}
