const std = @import("std");
const builtin = @import("builtin");
const ansi = @import("ansi_codes.zig");
const platform = @import("platform.zig");
const allocator = std.heap.page_allocator;
const File = @import("File.zig");

const TermSize = struct {
    width: i32,
    height: i32,
};

pub const AnsiTerminal = struct {
    const Self = @This();
    size: TermSize,
    stdin: File,
    stdout: File,
    tty_state: platform.TermAttr,

    pub fn init(io: std.Io) !Self {
        const stdin = File.init(std.Io.File.stdin().handle);
        const stdout = File.init(std.Io.File.stdout().handle);
        const tsize = try detectSize(stdout, io);

        var tty_state: platform.TermAttr = undefined;
        try platform.uncookStdout(stdout.handle, &tty_state);
        try platform.uncookStdin(stdin.handle, &tty_state);
        try stdout.write(ansi.ENTER_SCREEN);

        // TODO: check COLORTERM

        return .{
            .size = tsize,
            .stdin = stdin,
            .stdout = stdout,
            .tty_state = tty_state,
        };
    }
    pub fn deinit(self: *Self) void {
        platform.restoreStdout(self.stdout.handle, self.tty_state) catch unreachable;
        platform.restoreStdin(self.stdin.handle, self.tty_state) catch unreachable;
        self.stdout.write(ansi.EXIT_SCREEN) catch unreachable;
    }

    pub fn read(self: Self, buffer: []u8) !usize {
        const pready: usize = val: {
            if (builtin.target.os.tag == .windows) {
                break :val 1;
            } else {
                var pollfds = [_]std.posix.pollfd{.{ .fd = self.stdin.handle, .events = 1, .revents = 0 }};
                break :val try std.posix.poll(&pollfds, -1);
            }
        };
        if (pready > 0) {
            return try self.stdin.read(buffer);
        }
        return 0;
    }
};

fn in(needle: u8, comptime slice: []const u8) bool {
    inline for (slice) |ch| {
        if (needle == ch) return true;
    }
    return false;
}

fn detectSize(stdout: File, io: std.Io) !TermSize {
    return switch (builtin.target.os.tag) {
        .windows => detectSizeWindows(stdout),
        else => detectSizePosix(stdout.handle),
    } catch {
        return detectSizeUgly(io);
    };
}

fn detectSizePosix(handle: std.Io.File.Handle) !TermSize {
    var size = std.mem.zeroes(platform.constants.winsize);
    const err = std.c.ioctl(handle, platform.constants.T.IOCGWINSZ, @intFromPtr(&size));
    if (std.posix.errno(err) != .SUCCESS) {
        return std.posix.unexpectedErrno(@enumFromInt(err));
    }
    return .{
        .width = size.col,
        .height = size.row,
    };
}

fn detectSizeUgly(io: std.Io) !TermSize {
    const argv = [_][]const u8{ "stty", "size" };

    const result = try std.process.run(allocator, io, .{
        .argv = &argv
    });

    const line = result.stdout;

    var tsize: TermSize = undefined;
    var iter = std.mem.splitScalar(u8, line, ' ');
    var token_n: u8 = 0;
    while (iter.next()) |token| {
        if (token_n == 0) {
            tsize.height = std.fmt.parseInt(i32, token, 10) catch 24;
        } else {
            tsize.width = std.fmt.parseInt(i32, token, 10) catch 80;
        }
        token_n += 1;
    }
    return tsize;
}

fn detectSizeWindows(stdout: File) !TermSize {
    var buf: [256]u8 = undefined;
    var info: std.os.windows.CONSOLE_SCREEN_BUFFER_INFO = undefined;
    const res = std.os.windows.kernel32.GetConsoleScreenBufferInfo(stdout.handle, &info);
    if (res > 0) {
        return .{
            //.width = info.dwSize.X,
            //.height = info.dwSize.Y,
            .width = info.dwMaximumWindowSize.X,
            .height = info.dwMaximumWindowSize.Y,
        };
    }
    const err = std.os.windows.kernel32.GetLastError();
    const msg = try std.fmt.bufPrint(&buf, "console buf info error {}\n", .{err});
    try stdout.write(msg);
    return error.AccessDenied;
}
