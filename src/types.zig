const std = @import("std");
const crypto = std.crypto;
const mem = std.mem;
const math = std.math;

/// Block ID type for rsync algorithm
pub const BlockId = u32;

/// Rolling checksum structure (weak checksum)
pub const RollingSum = struct {
    a: u16,
    b: u16,

    pub fn init() RollingSum {
        return .{ .a = 0, .b = 0 };
    }

    pub fn update(self: *RollingSum, data: []const u8) void {
        var a: u32 = self.a;
        var b: u32 = self.b;

        for (data) |byte| {
            a = (a +% byte) % 65521;
            b = (b +% a) % 65521;
        }

        self.a = @intCast(a);
        self.b = @intCast(b);
    }

    pub fn updateWindow(self: *RollingSum, old_byte: u8, new_byte: u8, window_size: u32) void {
        var a: u32 = self.a;
        var b: u32 = self.b;

        a = (a -% old_byte +% new_byte) % 65521;
        b = (b -% (window_size *% old_byte) +% a) % 65521;

        self.a = @intCast(a);
        self.b = @intCast(b);
    }
};

/// Strong checksum (SHA-256 for security)
pub const StrongChecksum = [32]u8;

/// Block information structure
pub const BlockInfo = struct {
    rolling_sum: RollingSum,
    strong_checksum: StrongChecksum,
    offset: u64,
    size: u32,
};

/// File metadata
pub const FileMetadata = struct {
    filename: []const u8,
    size: u64,
    mtime: i64,
    checksum_method: []const u8,
    checksum: ?[]const u8,
    block_size: u32,
    total_blocks: u32,
};

/// URL information
pub const UrlInfo = struct {
    url: []const u8,
    is_compressed: bool,
    compression_type: ?[]const u8,
};

/// Range of bytes to download
pub const ByteRange = struct {
    start: u64,
    end: u64,

    pub fn length(self: ByteRange) u64 {
        return self.end - self.start;
    }
};

/// Download progress information
pub const ProgressInfo = struct {
    bytes_downloaded: u64,
    total_bytes: u64,
    blocks_completed: u32,
    total_blocks: u32,
    percentage: f32,

    pub fn update(self: *ProgressInfo, downloaded: u64, total: u64) void {
        self.bytes_downloaded = downloaded;
        self.total_bytes = total;
        if (total > 0) {
            self.percentage = @as(f32, @floatFromInt(downloaded)) / @as(f32, @floatFromInt(total)) * 100.0;
        }
    }
};

/// Zsync control file structure
pub const ZsyncControl = struct {
    metadata: FileMetadata,
    urls: std.ArrayList(UrlInfo),
    blocks: std.ArrayList(BlockInfo),
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) ZsyncControl {
        return .{
            .metadata = .{
                .filename = "",
                .size = 0,
                .mtime = 0,
                .checksum_method = "",
                .checksum = null,
                .block_size = 0,
                .total_blocks = 0,
            },
            .urls = std.ArrayList(UrlInfo).init(allocator),
            .blocks = std.ArrayList(BlockInfo).init(allocator),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *ZsyncControl) void {
        self.urls.deinit();
        self.blocks.deinit();
        if (self.metadata.checksum) |checksum| {
            self.allocator.free(checksum);
        }
    }
};

/// Client state for downloading
pub const ClientState = struct {
    control: *ZsyncControl,
    output_file: ?std.fs.File,
    output_path: []const u8,
    temp_file: ?std.fs.File,
    temp_path: []const u8,
    downloaded_blocks: std.AutoHashMap(BlockId, void),
    progress: ProgressInfo,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, control: *ZsyncControl) ClientState {
        return .{
            .control = control,
            .output_file = null,
            .output_path = "",
            .temp_file = null,
            .temp_path = "",
            .downloaded_blocks = std.AutoHashMap(BlockId, void).init(allocator),
            .progress = .{
                .bytes_downloaded = 0,
                .total_bytes = 0,
                .blocks_completed = 0,
                .total_blocks = 0,
                .percentage = 0.0,
            },
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *ClientState) void {
        self.downloaded_blocks.deinit();
        if (self.output_file) |file| {
            file.close();
        }
        if (self.temp_file) |file| {
            file.close();
        }
    }
};

/// Error types for the application
pub const Error = error{
    InvalidControlFile,
    NetworkError,
    FileError,
    ChecksumMismatch,
    InsufficientData,
    InvalidBlock,
    CompressionError,
    OutOfMemory,
    InvalidUrl,
    DownloadFailed,
};

/// Result type for operations
pub const Result = struct {
    is_success: bool,
    error_value: ?Error,

    pub fn success() Result {
        return .{ .is_success = true, .error_value = null };
    }

    pub fn makeError(err: Error) Result {
        return .{ .is_success = false, .error_value = err };
    }

    pub fn isSuccess(self: Result) bool {
        return self.is_success;
    }

    pub fn unwrap(self: Result) Error!void {
        if (self.is_success) {
            return;
        } else {
            return self.error_value.?;
        }
    }
};

/// Configuration for the client
pub const Config = struct {
    quiet: bool = false,
    verify_checksums: bool = true,
    max_retries: u32 = 3,
    timeout_seconds: u32 = 30,
    chunk_size: u32 = 8192,
    user_agent: []const u8 = "ZigSync/1.0",
    progress_callback: ?*const fn (ProgressInfo) void = null,
};

/// HTTP request/response types
pub const HttpMethod = enum {
    GET,
    HEAD,
    POST,
};

pub const HttpHeaders = std.StringHashMap([]const u8);

pub const HttpResponse = struct {
    status_code: u16,
    headers: HttpHeaders,
    body: []const u8,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) HttpResponse {
        return .{
            .status_code = 0,
            .headers = HttpHeaders.init(allocator),
            .body = "",
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *HttpResponse) void {
        self.headers.deinit();
        self.allocator.free(self.body);
    }
};
