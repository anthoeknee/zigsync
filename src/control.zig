const std = @import("std");
const types = @import("types.zig");
const rsync = @import("rsync.zig");
const mem = std.mem;
const fmt = std.fmt;

const Error = types.Error;
const ZsyncControl = types.ZsyncControl;
const FileMetadata = types.FileMetadata;
const UrlInfo = types.UrlInfo;
const BlockInfo = types.BlockInfo;
const RollingSum = types.RollingSum;
const StrongChecksum = types.StrongChecksum;

/// Parse a .zsync control file
pub fn parseControlFile(allocator: std.mem.Allocator, content: []const u8) !*ZsyncControl {
    const control = try allocator.create(ZsyncControl);
    control.* = ZsyncControl.init(allocator);

    var lines = mem.splitSequence(u8, content, "\n");

    while (lines.next()) |line| {
        const trimmed = mem.trim(u8, line, "\r\n");

        if (trimmed.len == 0) continue;
        if (mem.startsWith(u8, trimmed, "#")) continue; // Skip comments

        const colon_index = mem.indexOfScalar(u8, trimmed, ':') orelse continue;
        const key = mem.trim(u8, trimmed[0..colon_index], " ");
        const value = mem.trim(u8, trimmed[colon_index + 1 ..], " ");

        try parseControlLine(control, key, value);
    }

    // Validate required fields
    if (control.metadata.filename.len == 0) {
        return Error.InvalidControlFile;
    }
    if (control.metadata.size == 0) {
        return Error.InvalidControlFile;
    }
    if (control.metadata.block_size == 0) {
        return Error.InvalidControlFile;
    }
    if (control.urls.items.len == 0) {
        return Error.InvalidControlFile;
    }

    return control;
}

/// Parse a single line from the control file
fn parseControlLine(control: *ZsyncControl, key: []const u8, value: []const u8) !void {
    if (mem.eql(u8, key, "Filename")) {
        control.metadata.filename = try control.allocator.dupe(u8, value);
    } else if (mem.eql(u8, key, "Length")) {
        control.metadata.size = try fmt.parseInt(u64, value, 10);
    } else if (mem.eql(u8, key, "MTime")) {
        control.metadata.mtime = try fmt.parseInt(i64, value, 10);
    } else if (mem.eql(u8, key, "Blocksize")) {
        control.metadata.block_size = try fmt.parseInt(u32, value, 10);
    } else if (mem.eql(u8, key, "Hash-Lengths")) {
        // Parse hash lengths (rolling sum bytes, strong checksum bytes)
        var parts = mem.splitSequence(u8, value, ",");
        const rolling_bytes = try fmt.parseInt(u32, parts.next() orelse return Error.InvalidControlFile, 10);
        const strong_bytes = try fmt.parseInt(u32, parts.next() orelse return Error.InvalidControlFile, 10);

        // Validate hash lengths
        if (rolling_bytes != 2 or strong_bytes != 16) {
            return Error.InvalidControlFile;
        }
    } else if (mem.eql(u8, key, "URL")) {
        const url_info = UrlInfo{
            .url = try control.allocator.dupe(u8, value),
            .is_compressed = false,
            .compression_type = null,
        };
        try control.urls.append(url_info);
    } else if (mem.eql(u8, key, "Z-URL")) {
        const url_info = UrlInfo{
            .url = try control.allocator.dupe(u8, value),
            .is_compressed = true,
            .compression_type = try control.allocator.dupe(u8, "gzip"),
        };
        try control.urls.append(url_info);
    } else if (mem.eql(u8, key, "Hash")) {
        // Parse block hashes
        try parseBlockHashes(control, value);
    } else if (mem.eql(u8, key, "SHA-256")) {
        control.metadata.checksum_method = "SHA-256";
        control.metadata.checksum = try control.allocator.dupe(u8, value);
    } else if (mem.eql(u8, key, "Z-Filename")) {
        // Optional compressed filename - ignore for now
    } else if (mem.eql(u8, key, "Z-Map")) {
        // Parse compression map (for compressed files)
        try parseCompressionMap(control, value);
    } else {
        // Unknown key, ignore
    }
}

/// Parse block hashes from the control file
fn parseBlockHashes(control: *ZsyncControl, hash_data: []const u8) !void {
    // Each block has: rolling sum (2 bytes) + strong checksum (16 bytes)
    const block_hash_size = 2 + 16; // 18 bytes per block
    const num_blocks = hash_data.len / block_hash_size;

    control.metadata.total_blocks = @as(u32, @intCast(num_blocks));

    var block_id: u32 = 0;
    var offset: u64 = 0;
    var data_index: usize = 0;

    while (block_id < num_blocks and data_index + block_hash_size <= hash_data.len) : (block_id += 1) {
        // Parse rolling sum (2 bytes, little endian)
        const rolling_a = hash_data[data_index];
        const rolling_b = hash_data[data_index + 1];
        const rolling_sum = RollingSum{ .a = rolling_a, .b = rolling_b };

        // Parse strong checksum (16 bytes)
        var strong_checksum: StrongChecksum = undefined;
        @memcpy(strong_checksum[0..16], hash_data[data_index + 2 .. data_index + 18]);

        // Calculate block size (last block might be smaller)
        const block_size = if (block_id == num_blocks - 1)
            @as(u32, @intCast(control.metadata.size - offset))
        else
            control.metadata.block_size;

        // Add block info
        const block_info = BlockInfo{
            .rolling_sum = rolling_sum,
            .strong_checksum = strong_checksum,
            .offset = offset,
            .size = block_size,
        };

        try control.blocks.append(block_info);

        offset += block_size;
        data_index += block_hash_size;
    }
}

/// Parse compression map for compressed files
fn parseCompressionMap(control: *ZsyncControl, map_data: []const u8) !void {
    // This is a simplified implementation
    // In a full implementation, this would parse the gzip block map
    _ = control;
    _ = map_data;
    // TODO: Implement compression map parsing
}

/// Create a control file from file metadata
pub fn createControlFile(allocator: std.mem.Allocator, metadata: FileMetadata, urls: []const UrlInfo, blocks: []const BlockInfo) ![]const u8 {
    var content = std.ArrayList(u8).init(allocator);
    defer content.deinit();

    // Write metadata
    try fmt.format(content.writer(), "Filename: {s}\n", .{metadata.filename});
    try fmt.format(content.writer(), "Length: {d}\n", .{metadata.size});
    try fmt.format(content.writer(), "MTime: {d}\n", .{metadata.mtime});
    try fmt.format(content.writer(), "Blocksize: {d}\n", .{metadata.block_size});
    try fmt.format(content.writer(), "Hash-Lengths: 2,16\n", .{});

    // Write URLs
    for (urls) |url| {
        if (url.is_compressed) {
            try fmt.format(content.writer(), "Z-URL: {s}\n", .{url.url});
        } else {
            try fmt.format(content.writer(), "URL: {s}\n", .{url.url});
        }
    }

    // Write checksum if available
    if (metadata.checksum) |checksum| {
        try fmt.format(content.writer(), "SHA-256: {s}\n", .{checksum});
    }

    // Write block hashes
    try content.appendSlice("Hash:\n");
    for (blocks) |block| {
        // Write rolling sum (2 bytes)
        try content.append(block.rolling_sum.a);
        try content.append(block.rolling_sum.b);

        // Write strong checksum (16 bytes)
        try content.appendSlice(&block.strong_checksum);
    }

    return content.toOwnedSlice();
}

/// Validate a control file
pub fn validateControlFile(control: *ZsyncControl) !void {
    if (control.metadata.filename.len == 0) {
        return Error.InvalidControlFile;
    }
    if (control.metadata.size == 0) {
        return Error.InvalidControlFile;
    }
    if (control.metadata.block_size == 0) {
        return Error.InvalidControlFile;
    }
    if (control.urls.items.len == 0) {
        return Error.InvalidControlFile;
    }
    if (control.blocks.items.len == 0) {
        return Error.InvalidControlFile;
    }

    // Validate block sizes
    var total_size: u64 = 0;
    for (control.blocks.items) |block| {
        total_size += block.size;
    }

    if (total_size != control.metadata.size) {
        return Error.InvalidControlFile;
    }
}

/// Get the best URL for downloading (prefer uncompressed over compressed)
pub fn getBestUrl(control: *ZsyncControl) ?UrlInfo {
    // First try to find an uncompressed URL
    for (control.urls.items) |url| {
        if (!url.is_compressed) {
            return url;
        }
    }

    // Fall back to compressed URL if no uncompressed URL available
    if (control.urls.items.len > 0) {
        return control.urls.items[0];
    }

    return null;
}

/// Get all URLs for a specific type
pub fn getUrlsByType(control: *ZsyncControl, is_compressed: bool) std.ArrayList(UrlInfo) {
    var urls = std.ArrayList(UrlInfo).init(control.allocator);

    for (control.urls.items) |url| {
        if (url.is_compressed == is_compressed) {
            urls.append(url) catch continue;
        }
    }

    return urls;
}
