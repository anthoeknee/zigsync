const std = @import("std");
const types = @import("types.zig");
const net = std.net;
const mem = std.mem;
const fmt = std.fmt;

const Error = types.Error;
const HttpMethod = types.HttpMethod;
const HttpHeaders = types.HttpHeaders;
const HttpResponse = types.HttpResponse;
const ByteRange = types.ByteRange;

/// HTTP client for downloading files
pub const HttpClient = struct {
    allocator: std.mem.Allocator,
    timeout_seconds: u32,
    user_agent: []const u8,

    pub fn init(allocator: std.mem.Allocator, timeout_seconds: u32, user_agent: []const u8) HttpClient {
        return .{
            .allocator = allocator,
            .timeout_seconds = timeout_seconds,
            .user_agent = user_agent,
        };
    }

    /// Parse URL and extract host, port, and path
    pub fn parseUrl(url: []const u8) !struct { host: []const u8, port: u16, path: []const u8, is_https: bool } {
        if (!mem.startsWith(u8, url, "http://") and !mem.startsWith(u8, url, "https://")) {
            return Error.InvalidUrl;
        }

        const is_https = mem.startsWith(u8, url, "https://");
        const protocol_len: usize = if (is_https) 8 else 7;
        const url_without_protocol = url[protocol_len..];

        const slash_index = mem.indexOfScalar(u8, url_without_protocol, '/') orelse url_without_protocol.len;
        const host_port = url_without_protocol[0..slash_index];
        const path = if (slash_index < url_without_protocol.len) url_without_protocol[slash_index..] else "/";

        const colon_index = mem.indexOfScalar(u8, host_port, ':');
        const host = if (colon_index) |i| host_port[0..i] else host_port;
        const port = if (colon_index) |i|
            try fmt.parseInt(u16, host_port[i + 1 ..], 10)
        else if (is_https) @as(u16, 443) else @as(u16, 80);

        return .{
            .host = host,
            .port = port,
            .path = path,
            .is_https = is_https,
        };
    }

    /// Download a file with optional byte ranges
    pub fn downloadFile(self: *HttpClient, url: []const u8, ranges: ?[]const ByteRange) !HttpResponse {
        const url_info = try parseUrl(url);

        // Create TCP connection
        const addr = try net.Address.parseIp(url_info.host, url_info.port);
        const stream = try net.tcpConnectToAddress(addr);
        defer stream.close();

        // Note: Timeout functionality not available in current Zig version
        _ = self.timeout_seconds;

        // Build HTTP request
        var request = std.ArrayList(u8).init(self.allocator);
        defer request.deinit();

        const method = if (ranges != null) "GET" else "GET";
        try fmt.format(request.writer(), "{s} {s} HTTP/1.1\r\n", .{ method, url_info.path });
        try fmt.format(request.writer(), "Host: {s}\r\n", .{url_info.host});
        try fmt.format(request.writer(), "User-Agent: {s}\r\n", .{self.user_agent});
        try fmt.format(request.writer(), "Connection: close\r\n", .{});

        // Add range header if specified
        if (ranges) |range_list| {
            var range_header = std.ArrayList(u8).init(self.allocator);
            defer range_header.deinit();

            try range_header.appendSlice("Range: bytes=");
            for (range_list, 0..) |range, i| {
                if (i > 0) try range_header.appendSlice(",");
                try fmt.format(range_header.writer(), "{d}-{d}", .{ range.start, range.end - 1 });
            }
            try range_header.appendSlice("\r\n");
            try request.appendSlice(range_header.items);
        }

        try request.appendSlice("\r\n");

        // Send request
        try stream.writeAll(request.items);

        // Read response
        var response = HttpResponse.init(self.allocator);
        errdefer response.deinit();

        var reader = stream.reader();
        var line_buffer = std.ArrayList(u8).init(self.allocator);
        defer line_buffer.deinit();

        // Read status line
        try reader.streamUntilDelimiter(line_buffer.writer(), '\n', null);
        const status_line = mem.trimRight(u8, line_buffer.items, "\r\n");
        line_buffer.clearRetainingCapacity();

        // Parse status code
        const space_index = mem.indexOfScalar(u8, status_line, ' ') orelse return Error.NetworkError;
        const status_code_str = status_line[space_index + 1 ..];
        const second_space = mem.indexOfScalar(u8, status_code_str, ' ') orelse return Error.NetworkError;
        const status_code = try fmt.parseInt(u16, status_code_str[0..second_space], 10);
        response.status_code = status_code;

        // Read headers
        while (true) {
            try reader.streamUntilDelimiter(line_buffer.writer(), '\n', null);
            const header_line = mem.trimRight(u8, line_buffer.items, "\r\n");
            line_buffer.clearRetainingCapacity();

            if (header_line.len == 0) break; // Empty line marks end of headers

            const colon_index = mem.indexOfScalar(u8, header_line, ':') orelse continue;
            const key = mem.trim(u8, header_line[0..colon_index], " ");
            const value = mem.trim(u8, header_line[colon_index + 1 ..], " ");

            try response.headers.put(key, value);
        }

        // Read body
        var body = std.ArrayList(u8).init(self.allocator);
        defer body.deinit();

        var buffer: [4096]u8 = undefined;
        while (true) {
            const bytes_read = reader.read(&buffer) catch break;
            if (bytes_read == 0) break;
            try body.appendSlice(buffer[0..bytes_read]);
        }

        response.body = try body.toOwnedSlice();

        return response;
    }

    /// Download a control file (.zsync)
    pub fn downloadControlFile(self: *HttpClient, url: []const u8) ![]const u8 {
        var response = try self.downloadFile(url, null);
        defer response.deinit();

        if (response.status_code != 200) {
            return Error.NetworkError;
        }

        return response.body;
    }

    /// Download specific byte ranges from a file
    pub fn downloadRanges(self: *HttpClient, url: []const u8, ranges: []const ByteRange) ![]const u8 {
        var response = try self.downloadFile(url, ranges);
        defer response.deinit();

        if (response.status_code != 206 and response.status_code != 200) {
            return Error.NetworkError;
        }

        return response.body;
    }

    /// Check if a URL is accessible (HEAD request)
    pub fn checkUrl(self: *HttpClient, url: []const u8) !bool {
        const url_info = try parseUrl(url);

        const addr = try net.Address.parseIp(url_info.host, url_info.port);
        const stream = try net.tcpConnectToAddress(addr);
        defer stream.close();

        // Note: Timeout functionality not available in current Zig version
        _ = self.timeout_seconds;

        var request = std.ArrayList(u8).init(self.allocator);
        defer request.deinit();

        try fmt.format(request.writer(), "HEAD {s} HTTP/1.1\r\n", .{url_info.path});
        try fmt.format(request.writer(), "Host: {s}\r\n", .{url_info.host});
        try fmt.format(request.writer(), "User-Agent: {s}\r\n", .{self.user_agent});
        try fmt.format(request.writer(), "Connection: close\r\n", .{});
        try request.appendSlice("\r\n");

        try stream.writeAll(request.items);

        var reader = stream.reader();
        var line_buffer = std.ArrayList(u8).init(self.allocator);
        defer line_buffer.deinit();

        try reader.streamUntilDelimiter(line_buffer.writer(), '\n', null);
        const status_line = mem.trimRight(u8, line_buffer.items, "\r\n");
        line_buffer.clearRetainingCapacity();

        const space_index = mem.indexOfScalar(u8, status_line, ' ') orelse return false;
        const status_code_str = status_line[space_index + 1 ..];
        const second_space = mem.indexOfScalar(u8, status_code_str, ' ') orelse return false;
        const status_code = try fmt.parseInt(u16, status_code_str[0..second_space], 10);

        return status_code == 200;
    }
};

/// Parse HTTP headers from a string
pub fn parseHeaders(allocator: std.mem.Allocator, header_text: []const u8) !HttpHeaders {
    var headers = HttpHeaders.init(allocator);
    var lines = mem.splitSequence(u8, header_text, "\n");

    while (lines.next()) |line| {
        const trimmed = mem.trim(u8, line, "\r\n");
        if (trimmed.len == 0) continue;

        const colon_index = mem.indexOfScalar(u8, trimmed, ':') orelse continue;
        const key = mem.trim(u8, trimmed[0..colon_index], " ");
        const value = mem.trim(u8, trimmed[colon_index + 1 ..], " ");

        try headers.put(key, value);
    }

    return headers;
}

/// Extract content length from headers
pub fn getContentLength(headers: HttpHeaders) ?u64 {
    if (headers.get("Content-Length")) |length_str| {
        return std.fmt.parseInt(u64, length_str, 10) catch null;
    }
    return null;
}

/// Check if response supports range requests
pub fn supportsRanges(headers: HttpHeaders) bool {
    return headers.contains("Accept-Ranges") and
        mem.eql(u8, headers.get("Accept-Ranges") orelse "", "bytes");
}
