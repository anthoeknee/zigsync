const std = @import("std");
const types = @import("types.zig");
const rsync = @import("rsync.zig");
const http = @import("http.zig");
const control = @import("control.zig");
const mem = std.mem;
const fmt = std.fmt;

const Error = types.Error;
const Result = types.Result;
const Config = types.Config;
const ClientState = types.ClientState;
const ZsyncControl = types.ZsyncControl;
const ProgressInfo = types.ProgressInfo;
const ByteRange = types.ByteRange;
const BlockId = types.BlockId;

/// Main client for file synchronization
pub const Client = struct {
    allocator: std.mem.Allocator,
    config: Config,
    http_client: http.HttpClient,
    state: ?*ClientState,

    pub fn init(allocator: std.mem.Allocator, config: Config) Client {
        return .{
            .allocator = allocator,
            .config = config,
            .http_client = http.HttpClient.init(allocator, config.timeout_seconds, config.user_agent),
            .state = null,
        };
    }

    pub fn deinit(self: *Client) void {
        if (self.state) |state| {
            state.deinit();
            self.allocator.destroy(state);
        }
    }

    /// Main sync function
    pub fn syncFile(
        allocator: std.mem.Allocator,
        control_file_url: []const u8,
        input_file: ?[]const u8,
        output_file: ?[]const u8,
        seed_files: []const []const u8,
        config: Config,
    ) !Result {
        var client = Client.init(allocator, config);
        defer client.deinit();

        // Download and parse control file
        const control_content = try client.http_client.downloadControlFile(control_file_url);
        defer allocator.free(control_content);

        const control_data = try control.parseControlFile(allocator, control_content);
        defer control_data.deinit();
        defer allocator.destroy(control_data);

        // Validate control file
        try control.validateControlFile(control_data);

        // Initialize client state
        var state = try allocator.create(ClientState);
        state.* = ClientState.init(allocator, control_data);
        client.state = state;

        // Set output filename
        state.output_path = if (output_file) |path|
            try allocator.dupe(u8, path)
        else
            try allocator.dupe(u8, control_data.metadata.filename);

        // Process input file if provided
        if (input_file) |input_path| {
            try client.processInputFile(input_path);
        }

        // Process seed files
        for (seed_files) |seed_path| {
            try client.processSeedFile(seed_path);
        }

        // Download missing blocks
        try client.downloadMissingBlocks();

        // Verify final file
        try client.verifyFinalFile();

        // Move temp file to final location
        try client.finalizeDownload();

        return Result.success();
    }

    /// Process input file (existing version)
    fn processInputFile(self: *Client, input_path: []const u8) !void {
        const state = self.state.?;
        const control_data = state.control;

        // Create rsync state
        var rsync_state = rsync.RsyncState.init(
            self.allocator,
            control_data.metadata.block_size,
            control_data.metadata.total_blocks,
        );
        defer rsync_state.deinit();

        // Add all blocks from control file to rsync state
        for (control_data.blocks.items, 0..) |block_info, block_id| {
            try rsync_state.addBlock(
                @as(BlockId, @intCast(block_id)),
                block_info.rolling_sum,
                block_info.strong_checksum,
                block_info.offset,
                block_info.size,
            );
        }

        // Find matching blocks in input file
        const matches = try rsync_state.processSourceFile(input_path);
        defer matches.deinit();

        // Mark matched blocks as downloaded
        for (matches.items) |range| {
            const block_id = @as(BlockId, @intCast(range.start / control_data.metadata.block_size));
            try state.downloaded_blocks.put(block_id, {});
        }

        // Update progress
        state.progress.update(
            state.downloaded_blocks.count() * control_data.metadata.block_size,
            control_data.metadata.size,
        );

        if (self.config.progress_callback) |callback| {
            callback(state.progress);
        }
    }

    /// Process seed file
    fn processSeedFile(self: *Client, seed_path: []const u8) !void {
        // Similar to processInputFile but for seed files
        try self.processInputFile(seed_path);
    }

    /// Download missing blocks
    fn downloadMissingBlocks(self: *Client) !void {
        const state = self.state.?;
        const control_data = state.control;

        // Create rsync state for getting needed blocks
        var rsync_state = rsync.RsyncState.init(
            self.allocator,
            control_data.metadata.block_size,
            control_data.metadata.total_blocks,
        );
        defer rsync_state.deinit();

        // Add all blocks from control file to rsync state
        for (control_data.blocks.items, 0..) |block_info, block_id| {
            try rsync_state.addBlock(
                @as(BlockId, @intCast(block_id)),
                block_info.rolling_sum,
                block_info.strong_checksum,
                block_info.offset,
                block_info.size,
            );
        }

        // Get needed blocks
        const needed_blocks = try rsync_state.getNeededBlocks(state.downloaded_blocks);
        defer needed_blocks.deinit();

        if (needed_blocks.items.len == 0) {
            return; // All blocks already downloaded
        }

        // Get best URL for downloading
        const url_info = control.getBestUrl(control_data) orelse {
            return Error.InvalidControlFile;
        };

        // Create temporary file for downloading
        const temp_path = try fmt.allocPrint(
            self.allocator,
            "{s}.zigsync.tmp",
            .{state.output_path},
        );
        defer self.allocator.free(temp_path);

        state.temp_file = try std.fs.cwd().createFile(temp_path, .{});
        state.temp_path = try self.allocator.dupe(u8, temp_path);

        // Download blocks in chunks
        const chunk_size = 10; // Download 10 blocks at a time
        var i: usize = 0;
        while (i < needed_blocks.items.len) : (i += chunk_size) {
            const end_index = @min(i + chunk_size, needed_blocks.items.len);
            const chunk = needed_blocks.items[i..end_index];

            try self.downloadBlockChunk(chunk, url_info);
        }
    }

    /// Download a chunk of blocks
    fn downloadBlockChunk(self: *Client, ranges: []const ByteRange, url_info: types.UrlInfo) !void {
        const state = self.state.?;
        const control_data = state.control;

        // Download the ranges
        const data = try self.http_client.downloadRanges(url_info.url, ranges);
        defer self.allocator.free(data);

        // Write data to temp file
        const temp_file = state.temp_file.?;
        try temp_file.writeAll(data);

        // Mark blocks as downloaded
        for (ranges) |range| {
            const block_id = @as(BlockId, @intCast(range.start / control_data.metadata.block_size));
            try state.downloaded_blocks.put(block_id, {});
        }

        // Update progress
        var downloaded_bytes: u64 = 0;
        for (ranges) |range| {
            downloaded_bytes += range.length();
        }

        state.progress.bytes_downloaded += downloaded_bytes;
        state.progress.update(state.progress.bytes_downloaded, control_data.metadata.size);

        if (self.config.progress_callback) |callback| {
            callback(state.progress);
        }
    }

    /// Verify the final file
    fn verifyFinalFile(self: *Client) !void {
        const state = self.state.?;
        const control_data = state.control;

        if (!self.config.verify_checksums) {
            return;
        }

        if (control_data.metadata.checksum) |expected_checksum| {
            const temp_file = state.temp_file.?;
            try temp_file.seekTo(0);

            // Calculate SHA-256 of the downloaded file
            var hash: [32]u8 = undefined;
            var hasher = std.crypto.hash.sha2.Sha256.init(.{});

            var buffer: [8192]u8 = undefined;
            while (true) {
                const bytes_read = try temp_file.reader().read(&buffer);
                if (bytes_read == 0) break;
                hasher.update(buffer[0..bytes_read]);
            }
            hasher.final(&hash);

            // Convert expected checksum from hex string
            var expected_bytes: [32]u8 = undefined;
            _ = try fmt.hexToBytes(&expected_bytes, expected_checksum);

            if (!mem.eql(u8, &hash, &expected_bytes)) {
                return Error.ChecksumMismatch;
            }
        }
    }

    /// Finalize the download by moving temp file to final location
    fn finalizeDownload(self: *Client) !void {
        const state = self.state.?;
        const temp_file = state.temp_file.?;
        temp_file.close();
        state.temp_file = null;

        // Move temp file to final location
        try std.fs.rename(std.fs.cwd(), state.temp_path, std.fs.cwd(), state.output_path);

        // Note: Setting modification time not implemented in this version
        _ = state.control.metadata.mtime;
    }
};

/// Convenience function for syncing a file
pub fn syncFile(
    allocator: std.mem.Allocator,
    control_file_url: []const u8,
    input_file: ?[]const u8,
    output_file: ?[]const u8,
    seed_files: []const []const u8,
    config: Config,
) !Result {
    return Client.syncFile(
        allocator,
        control_file_url,
        input_file,
        output_file,
        seed_files,
        config,
    );
}
