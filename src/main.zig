const std = @import("std");
const types = @import("types.zig");
const rsync = @import("rsync.zig");
const http = @import("http.zig");
const control = @import("control.zig");
const client = @import("client.zig");

const Allocator = std.mem.Allocator;
const print = std.debug.print;

pub fn main() !void {
    // Initialize allocator
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Parse command line arguments
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    if (args.len < 2) {
        printUsage();
        std.process.exit(1);
    }

    var config = types.Config{};
    var control_file_url: ?[]const u8 = null;
    var output_file: ?[]const u8 = null;
    var input_file: ?[]const u8 = null;
    var seed_files = std.ArrayList([]const u8).init(allocator);
    defer seed_files.deinit();

    // Parse arguments
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];

        if (std.mem.startsWith(u8, arg, "-")) {
            if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
                printUsage();
                return;
            } else if (std.mem.eql(u8, arg, "-v") or std.mem.eql(u8, arg, "--version")) {
                printVersion();
                return;
            } else if (std.mem.eql(u8, arg, "-q") or std.mem.eql(u8, arg, "--quiet")) {
                config.quiet = true;
            } else if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
                i += 1;
                if (i >= args.len) {
                    print("Error: -o requires a filename\n", .{});
                    std.process.exit(1);
                }
                output_file = args[i];
            } else if (std.mem.eql(u8, arg, "-i") or std.mem.eql(u8, arg, "--input")) {
                i += 1;
                if (i >= args.len) {
                    print("Error: -i requires a filename\n", .{});
                    std.process.exit(1);
                }
                input_file = args[i];
            } else if (std.mem.startsWith(u8, arg, "-s")) {
                i += 1;
                if (i >= args.len) {
                    print("Error: -s requires a filename\n", .{});
                    std.process.exit(1);
                }
                seed_files.append(args[i]) catch |err| {
                    print("Error adding seed file: {}\n", .{err});
                    std.process.exit(1);
                };
            } else {
                print("Unknown option: {s}\n", .{arg});
                printUsage();
                std.process.exit(1);
            }
        } else {
            // This should be the control file URL
            if (control_file_url != null) {
                print("Error: Multiple control files specified\n", .{});
                std.process.exit(1);
            }
            control_file_url = arg;
        }
    }

    if (control_file_url == null) {
        print("Error: No control file URL specified\n", .{});
        printUsage();
        std.process.exit(1);
    }

    // Set up progress callback
    if (!config.quiet) {
        config.progress_callback = progressCallback;
    }

    // Run the sync operation
    const result = try client.syncFile(
        allocator,
        control_file_url.?,
        input_file,
        output_file,
        seed_files.items,
        config,
    );

    if (result.isSuccess()) {
        if (!config.quiet) {
            print("Download completed successfully!\n", .{});
        }
    } else {
        const err = result.unwrap() catch unreachable;
        print("Error: {}\n", .{err});
        std.process.exit(1);
    }
}

fn printUsage() void {
    print(
        \\ZigSync - Fast and secure file synchronization
        \\
        \\Usage: zigsync [OPTIONS] <control-file-url>
        \\
        \\Options:
        \\  -h, --help           Show this help message
        \\  -v, --version        Show version information
        \\  -q, --quiet          Suppress progress output
        \\  -o, --output FILE    Specify output filename
        \\  -i, --input FILE     Specify input file (existing version)
        \\  -s FILE              Add seed file for faster sync
        \\
        \\Examples:
        \\  zigsync https://example.com/file.zsync
        \\  zigsync -i old-file.iso -o new-file.iso https://example.com/file.zsync
        \\  zigsync -s seed1.iso -s seed2.iso https://example.com/file.zsync
        \\
    , .{});
}

fn printVersion() void {
    print("ZigSync 1.0.0\n", .{});
    print("A fast and secure file synchronization tool\n", .{});
    print("Written in Zig\n", .{});
}

fn progressCallback(progress: types.ProgressInfo) void {
    const bar_width = 50;
    const filled = @as(u32, @intFromFloat(progress.percentage * @as(f32, @floatFromInt(bar_width)) / 100.0));

    print("\r[", .{});
    var i: u32 = 0;
    while (i < bar_width) : (i += 1) {
        if (i < filled) {
            print("=", .{});
        } else if (i == filled) {
            print(">", .{});
        } else {
            print(" ", .{});
        }
    }
    print("] {d:.1}% ({d}/{d} bytes)", .{
        progress.percentage,
        progress.bytes_downloaded,
        progress.total_bytes,
    });

    if (progress.percentage >= 100.0) {
        print("\n", .{});
    }
}
