const std = @import("std");
const types = @import("types.zig");
const rsync = @import("rsync.zig");
const http = @import("http.zig");
const control = @import("control.zig");
const client = @import("client.zig");

// Re-export main types
pub const types_module = types;
pub const rsync_module = rsync;
pub const http_module = http;
pub const control_module = control;
pub const client_module = client;

// Re-export commonly used types
pub const Error = types.Error;
pub const Result = types.Result;
pub const Config = types.Config;
pub const Client = client.Client;
pub const HttpClient = http.HttpClient;
pub const RsyncState = rsync.RsyncState;
pub const ZsyncControl = types.ZsyncControl;

// Convenience functions
pub const syncFile = client.syncFile;
pub const parseControlFile = control.parseControlFile;
pub const createControlFile = control.createControlFile;
pub const validateControlFile = control.validateControlFile;

// Test the library
test "basic functionality" {
    // Test rolling sum calculation
    const data = "Hello, World!";
    const rolling_sum = rsync.RsyncState.calculateRollingSum(data);
    try std.testing.expect(rolling_sum.a != 0 or rolling_sum.b != 0);

    // Test strong checksum calculation
    const strong_checksum = rsync.RsyncState.calculateStrongChecksum(data);
    try std.testing.expect(strong_checksum[0] != 0);

    // Test block size calculation
    const block_size = rsync.calculateOptimalBlockSize(1024 * 1024);
    try std.testing.expect(block_size > 0);

    // Test block count calculation
    const block_count = rsync.calculateBlockCount(1024 * 1024, 8192);
    try std.testing.expect(block_count > 0);
}

test "URL parsing" {
    // Test HTTP URL parsing
    const http_url = "http://example.com/path/file.txt";
    const http_info = try http.HttpClient.parseUrl(http_url);
    try std.testing.expectEqualStrings("example.com", http_info.host);
    try std.testing.expectEqual(@as(u16, 80), http_info.port);
    try std.testing.expectEqualStrings("/path/file.txt", http_info.path);
    try std.testing.expect(!http_info.is_https);

    // Test HTTPS URL parsing
    const https_url = "https://example.com:443/path/file.txt";
    const https_info = try http.HttpClient.parseUrl(https_url);
    try std.testing.expectEqualStrings("example.com", https_info.host);
    try std.testing.expectEqual(@as(u16, 443), https_info.port);
    try std.testing.expectEqualStrings("/path/file.txt", https_info.path);
    try std.testing.expect(https_info.is_https);
}

test "rolling sum window update" {
    var sum = types.RollingSum.init();
    sum.update("Hello");

    const original_a = sum.a;
    const original_b = sum.b;

    sum.updateWindow('H', 'W', 5);

    // The sum should have changed
    try std.testing.expect(sum.a != original_a or sum.b != original_b);
}

test "progress info update" {
    var progress = types.ProgressInfo{
        .bytes_downloaded = 0,
        .total_bytes = 100,
        .blocks_completed = 0,
        .total_blocks = 10,
        .percentage = 0.0,
    };

    progress.update(50, 100);
    try std.testing.expectEqual(@as(f32, 50.0), progress.percentage);
    try std.testing.expectEqual(@as(u64, 50), progress.bytes_downloaded);
}

test "byte range length" {
    const range = types.ByteRange{ .start = 100, .end = 200 };
    try std.testing.expectEqual(@as(u64, 100), range.length());
}

test "error handling" {
    // Test invalid URL
    const invalid_url = "not-a-url";
    const result = http.HttpClient.parseUrl(invalid_url);
    try std.testing.expectError(types.Error.InvalidUrl, result);
}
