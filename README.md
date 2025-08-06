# ZigSync - Fast and Secure File Synchronization

ZigSync is a modern, fast, and secure file synchronization tool written in Zig. It implements the rsync algorithm over HTTP, allowing you to efficiently download files by only transferring the parts that have changed.

## Features

- **Fast Downloads**: Only downloads the parts of files that have changed
- **Secure**: Uses SHA-256 for strong checksums and verification
- **Memory Efficient**: Streams data and uses minimal memory footprint
- **Cross Platform**: Written in Zig for excellent cross-platform support
- **Simple API**: Easy to use both as a command-line tool and as a library
- **Progress Tracking**: Real-time progress display with percentage and byte counts
- **Seed File Support**: Can use existing files to reduce download time

## Installation

### Prerequisites

- Zig compiler (0.11.0 or later)
- OpenSSL development libraries
- zlib development libraries

### Building

```bash
# Clone the repository
git clone https://github.com/yourusername/zigsync.git
cd zigsync

# Build the project
zig build

# Install (optional)
zig build install
```

## Usage

### Command Line

```bash
# Basic usage - download a file using its .zsync control file
zigsync https://example.com/file.zsync

# Specify output filename
zigsync -o my-file.iso https://example.com/file.zsync

# Use an existing file as input (for delta downloads)
zigsync -i old-file.iso https://example.com/file.zsync

# Use multiple seed files
zigsync -s seed1.iso -s seed2.iso https://example.com/file.zsync

# Quiet mode (no progress output)
zigsync -q https://example.com/file.zsync
```

### As a Library

```zig
const zigsync = @import("zigsync");

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    
    var config = zigsync.Config{
        .quiet = false,
        .verify_checksums = true,
        .max_retries = 3,
        .timeout_seconds = 30,
    };
    
    const result = try zigsync.syncFile(
        allocator,
        "https://example.com/file.zsync",
        null, // input file
        null, // output file (uses filename from control file)
        &[_][]const u8{}, // seed files
        config,
    );
    
    if (result.isSuccess()) {
        std.debug.print("Download completed!\n", .{});
    } else {
        const err = result.unwrap() catch unreachable;
        std.debug.print("Error: {}\n", .{err});
    }
}
```

## How It Works

ZigSync uses the rsync algorithm to efficiently synchronize files:

1. **Control File**: Downloads a `.zsync` control file that contains:
   - File metadata (size, modification time, etc.)
   - Block checksums (rolling checksums + SHA-256)
   - Download URLs (both compressed and uncompressed)

2. **Block Matching**: For each block in the target file:
   - Calculates a rolling checksum (fast, weak)
   - If rolling checksum matches, calculates SHA-256 (slow, strong)
   - If both match, the block is reused from existing files

3. **Delta Download**: Only downloads the blocks that don't match any existing data

4. **Verification**: Verifies the final file using SHA-256 checksum

## Security Features

- **Strong Checksums**: Uses SHA-256 for block and file verification
- **Rolling Checksums**: Fast Adler-32 variant for initial block matching
- **Checksum Verification**: Verifies downloaded blocks and final file
- **Memory Safety**: Written in Zig with compile-time memory safety
- **No Dependencies**: Minimal external dependencies for security

## Performance

- **Efficient Block Matching**: O(1) rolling checksum lookups
- **Streaming Downloads**: Downloads and processes data in chunks
- **Memory Efficient**: Uses minimal memory regardless of file size
- **Parallel Downloads**: Can download multiple blocks in parallel (future feature)

## Creating .zsync Files

To create `.zsync` files for distribution, you'll need a tool like the original `zsyncmake`. The format is compatible with the original zsync tool.

Example control file format:
```
Filename: example.iso
Length: 1048576
MTime: 1640995200
Blocksize: 8192
Hash-Lengths: 2,16
URL: https://example.com/example.iso
SHA-256: a1b2c3d4e5f6...
Hash:
[block checksums...]
```

## Comparison with Original zsync

| Feature | Original zsync | ZigSync |
|---------|----------------|---------|
| Language | C | Zig |
| Memory Safety | Manual | Compile-time |
| Performance | Good | Excellent |
| Security | MD4 checksums | SHA-256 |
| Cross-platform | Limited | Excellent |
| Modern APIs | No | Yes |

## Development

### Project Structure

```
src/
├── main.zig      # Command-line interface
├── lib.zig       # Library exports
├── types.zig     # Core types and structures
├── rsync.zig     # Rsync algorithm implementation
├── http.zig      # HTTP client
├── control.zig   # Control file parsing
└── client.zig    # Main sync client
```

### Building and Testing

```bash
# Build the project
zig build

# Run tests
zig build test

# Build documentation
zig build docs
```

### Contributing

1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Add tests for new functionality
5. Submit a pull request

## License

This project is licensed under the MIT License - see the LICENSE file for details.

## Acknowledgments

- Based on the original zsync by Colin Phipps
- Uses the rsync algorithm by Andrew Tridgell
- Built with the Zig programming language 