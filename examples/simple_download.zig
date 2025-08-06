const std = @import("std");
const zigsync = @import("zigsync");

pub fn main() !void {
    // Initialize allocator
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Configuration
    const config = zigsync.Config{
        .quiet = false,
        .verify_checksums = true,
        .max_retries = 3,
        .timeout_seconds = 30,
        .progress_callback = progressCallback,
    };

    // Example usage - replace with actual .zsync URL
    const control_url = "https://example.com/file.zsync";

    std.debug.print("Starting download of: {s}\n", .{control_url});

    const result = try zigsync.syncFile(
        allocator,
        control_url,
        null, // input file (existing version)
        null, // output file (uses filename from control file)
        &[_][]const u8{}, // seed files
        config,
    );

    if (result.isSuccess()) {
        std.debug.print("Download completed successfully!\n", .{});
    } else {
        const err = result.unwrap() catch unreachable;
        std.debug.print("Download failed: {}\n", .{err});
        std.process.exit(1);
    }
}

fn progressCallback(progress: zigsync.ProgressInfo) void {
    const bar_width = 30;
    const filled = @as(u32, @intFromFloat(progress.percentage * @as(f32, @floatFromInt(bar_width)) / 100.0));

    std.debug.print("\r[", .{});
    var i: u32 = 0;
    while (i < bar_width) : (i += 1) {
        if (i < filled) {
            std.debug.print("=", .{});
        } else if (i == filled) {
            std.debug.print(">", .{});
        } else {
            std.debug.print(" ", .{});
        }
    }
    std.debug.print("] {d:.1}%", .{progress.percentage});

    if (progress.percentage >= 100.0) {
        std.debug.print("\n", .{});
    }
}
