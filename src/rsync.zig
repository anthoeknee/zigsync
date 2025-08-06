const std = @import("std");
const types = @import("types.zig");
const crypto = std.crypto;
const mem = std.mem;
const math = std.math;

const BlockId = types.BlockId;
const RollingSum = types.RollingSum;
const StrongChecksum = types.StrongChecksum;
const BlockInfo = types.BlockInfo;
const Error = types.Error;

/// Rsync algorithm state for block matching
pub const RsyncState = struct {
    block_size: u32,
    total_blocks: u32,
    blocks: std.ArrayList(BlockInfo),
    block_map: std.AutoHashMap(RollingSum, std.ArrayList(BlockId)),
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, block_size: u32, total_blocks: u32) RsyncState {
        return .{
            .block_size = block_size,
            .total_blocks = total_blocks,
            .blocks = std.ArrayList(BlockInfo).init(allocator),
            .block_map = std.AutoHashMap(RollingSum, std.ArrayList(BlockId)).init(allocator),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *RsyncState) void {
        self.blocks.deinit();

        var it = self.block_map.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.deinit();
        }
        self.block_map.deinit();
    }

    /// Add a block to the rsync state
    pub fn addBlock(self: *RsyncState, block_id: BlockId, rolling_sum: RollingSum, strong_checksum: StrongChecksum, offset: u64, size: u32) !void {
        const block_info = BlockInfo{
            .rolling_sum = rolling_sum,
            .strong_checksum = strong_checksum,
            .offset = offset,
            .size = size,
        };

        try self.blocks.append(block_info);

        // Add to rolling sum map for fast lookup
        if (self.block_map.get(rolling_sum)) |existing_block_ids| {
            // Create a new list with the existing items plus the new one
            var new_list = std.ArrayList(BlockId).init(self.allocator);
            try new_list.appendSlice(existing_block_ids.items);
            try new_list.append(block_id);
            try self.block_map.put(rolling_sum, new_list);
        } else {
            var new_list = std.ArrayList(BlockId).init(self.allocator);
            try new_list.append(block_id);
            try self.block_map.put(rolling_sum, new_list);
        }
    }

    /// Calculate rolling checksum for a block of data
    pub fn calculateRollingSum(data: []const u8) RollingSum {
        var sum = RollingSum.init();
        sum.update(data);
        return sum;
    }

    /// Calculate strong checksum (SHA-256) for a block of data
    pub fn calculateStrongChecksum(data: []const u8) StrongChecksum {
        var hash: [32]u8 = undefined;
        crypto.hash.sha2.Sha256.hash(data, &hash, .{});
        return hash;
    }

    /// Find matching blocks in source data
    pub fn findMatches(self: *RsyncState, source_data: []const u8, _: u64) !std.ArrayList(types.ByteRange) {
        var matches = std.ArrayList(types.ByteRange).init(self.allocator);

        if (source_data.len < self.block_size) {
            return matches;
        }

        var window = std.ArrayList(u8).init(self.allocator);
        defer window.deinit();

        // Initialize window with first block
        try window.appendSlice(source_data[0..@min(self.block_size, source_data.len)]);
        var rolling_sum = calculateRollingSum(window.items);

        var data_index: usize = 0;

        while (data_index + self.block_size <= source_data.len) : (data_index += 1) {
            // Check if this rolling sum exists in our block map
            if (self.block_map.get(rolling_sum)) |block_ids| {
                // Check strong checksums for all blocks with this rolling sum
                const block_data = source_data[data_index .. data_index + self.block_size];
                const strong_sum = calculateStrongChecksum(block_data);

                for (block_ids.items) |block_id| {
                    if (block_id < self.blocks.items.len) {
                        const block_info = self.blocks.items[block_id];
                        if (mem.eql(u8, &block_info.strong_checksum, &strong_sum)) {
                            // Found a match!
                            try matches.append(.{
                                .start = block_info.offset,
                                .end = block_info.offset + block_info.size,
                            });
                            break;
                        }
                    }
                }
            }

            // Slide window for next iteration
            if (data_index + self.block_size < source_data.len) {
                const old_byte = window.items[0];
                const new_byte = source_data[data_index + self.block_size];

                // Remove first byte and add new byte
                _ = window.orderedRemove(0);
                window.append(new_byte) catch unreachable;

                // Update rolling sum
                rolling_sum.updateWindow(old_byte, new_byte, self.block_size);
            }
        }

        return matches;
    }

    /// Process source file and find all matching blocks
    pub fn processSourceFile(self: *RsyncState, file_path: []const u8) !std.ArrayList(types.ByteRange) {
        const file = try std.fs.cwd().openFile(file_path, .{});
        defer file.close();

        const stat = try file.stat();
        const file_size = stat.size;

        var matches = std.ArrayList(types.ByteRange).init(self.allocator);
        var buffer = try self.allocator.alloc(u8, self.block_size * 2);
        defer self.allocator.free(buffer);

        var offset: u64 = 0;
        var window = std.ArrayList(u8).init(self.allocator);
        defer window.deinit();

        while (offset < file_size) {
            const read_size = @min(buffer.len, file_size - offset);
            const bytes_read = try file.reader().read(buffer[0..read_size]);

            if (bytes_read < self.block_size) {
                break;
            }

            // Initialize window
            window.clearRetainingCapacity();
            try window.appendSlice(buffer[0..self.block_size]);
            var rolling_sum = calculateRollingSum(window.items);

            var data_index: usize = 0;
            while (data_index + self.block_size <= bytes_read) : (data_index += 1) {
                // Check for matches
                if (self.block_map.get(rolling_sum)) |block_ids| {
                    const block_data = buffer[data_index .. data_index + self.block_size];
                    const strong_sum = calculateStrongChecksum(block_data);

                    for (block_ids.items) |block_id| {
                        if (block_id < self.blocks.items.len) {
                            const block_info = self.blocks.items[block_id];
                            if (mem.eql(u8, &block_info.strong_checksum, &strong_sum)) {
                                // Found a match!
                                try matches.append(.{
                                    .start = block_info.offset,
                                    .end = block_info.offset + block_info.size,
                                });
                                break;
                            }
                        }
                    }
                }

                // Slide window for next iteration
                if (data_index + self.block_size < bytes_read) {
                    const old_byte = window.items[0];
                    const new_byte = buffer[data_index + self.block_size];

                    _ = window.orderedRemove(0);
                    window.append(new_byte) catch unreachable;

                    rolling_sum.updateWindow(old_byte, new_byte, self.block_size);
                }
            }

            offset += bytes_read - self.block_size + 1;
        }

        return matches;
    }

    /// Get the list of blocks that need to be downloaded
    pub fn getNeededBlocks(self: *RsyncState, downloaded_blocks: std.AutoHashMap(BlockId, void)) !std.ArrayList(types.ByteRange) {
        var needed = std.ArrayList(types.ByteRange).init(self.allocator);

        var block_id: BlockId = 0;
        while (block_id < self.blocks.items.len) : (block_id += 1) {
            if (!downloaded_blocks.contains(block_id)) {
                const block_info = self.blocks.items[block_id];
                try needed.append(.{
                    .start = block_info.offset,
                    .end = block_info.offset + block_info.size,
                });
            }
        }

        return needed;
    }
};

/// Calculate optimal block size based on file size
pub fn calculateOptimalBlockSize(file_size: u64) u32 {
    // Use 2KB blocks for small files, 8KB for medium files, 16KB for large files
    if (file_size < 1024 * 1024) { // < 1MB
        return 2048;
    } else if (file_size < 100 * 1024 * 1024) { // < 100MB
        return 8192;
    } else {
        return 16384;
    }
}

/// Calculate the number of blocks needed for a file
pub fn calculateBlockCount(file_size: u64, block_size: u32) u32 {
    return @intCast((file_size + block_size - 1) / block_size);
}
